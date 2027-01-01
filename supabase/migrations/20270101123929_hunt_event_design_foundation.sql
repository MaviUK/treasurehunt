-- HuntLocal: private admin-only event design. No live gameplay or payment privileges.
create table public.hunt_admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  granted_at timestamptz not null default now()
);
alter table public.hunt_admins enable row level security;
revoke all on public.hunt_admins from anon, authenticated;
grant select on public.hunt_admins to authenticated;
create policy "Admins can read own membership" on public.hunt_admins for select to authenticated
using (user_id = (select auth.uid()));

create table public.hunt_series (
  id uuid primary key default gen_random_uuid(),
  title text not null check (length(trim(title)) between 1 and 100),
  town text not null check (length(trim(town)) between 1 and 100),
  recurrence text not null check (recurrence in ('once','weekly','monthly','custom')),
  interval_days integer not null default 14 check (interval_days between 1 and 365),
  first_date date not null,
  start_time time not null,
  timezone text not null default 'Europe/London' check (timezone = 'Europe/London'),
  created_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now()
);
create index hunt_series_creator_idx on public.hunt_series(created_by);
alter table public.hunt_series enable row level security;
revoke all on public.hunt_series from anon, authenticated;
grant select, insert on public.hunt_series to authenticated;
create policy "Admins read series" on public.hunt_series for select to authenticated
using (exists (select 1 from public.hunt_admins where user_id = (select auth.uid())));
create policy "Admins create series" on public.hunt_series for insert to authenticated
with check (created_by = (select auth.uid()) and exists (select 1 from public.hunt_admins where user_id = (select auth.uid())));

create table public.hunt_event_drafts (
  id uuid primary key default gen_random_uuid(),
  series_id uuid not null references public.hunt_series(id),
  title text not null check (length(trim(title)) between 1 and 100),
  town text not null check (length(trim(town)) between 1 and 100),
  event_date date not null,
  start_time time not null,
  max_teams integer not null default 100 check (max_teams between 2 and 1000),
  min_players integer not null default 2 check (min_players between 2 and 20),
  max_players integer not null default 4 check (max_players between min_players and 20),
  prize_pence integer not null default 0 check (prize_pence between 0 and 10000000),
  -- Coordinates, clue text, private answer sets, and challenge definitions stay on the admin-only draft.
  checkpoints jsonb not null default '[]'::jsonb check (jsonb_typeof(checkpoints) = 'array' and jsonb_array_length(checkpoints) <= 100),
  state text not null default 'draft' check (state in ('draft','archived')),
  revision integer not null default 1 check (revision > 0),
  created_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (series_id,event_date,start_time)
);
create index hunt_event_drafts_creator_idx on public.hunt_event_drafts(created_by);
create index hunt_event_drafts_date_idx on public.hunt_event_drafts(event_date);
alter table public.hunt_event_drafts enable row level security;
revoke all on public.hunt_event_drafts from anon, authenticated;
grant select, insert on public.hunt_event_drafts to authenticated;
grant update (title,town,event_date,start_time,max_teams,min_players,max_players,prize_pence,checkpoints,state) on public.hunt_event_drafts to authenticated;
create policy "Admins read event drafts" on public.hunt_event_drafts for select to authenticated
using (exists (select 1 from public.hunt_admins where user_id=(select auth.uid())));
create policy "Admins create event drafts" on public.hunt_event_drafts for insert to authenticated
with check (created_by=(select auth.uid()) and exists (select 1 from public.hunt_admins where user_id=(select auth.uid())));
create policy "Admins update event drafts" on public.hunt_event_drafts for update to authenticated
using (exists (select 1 from public.hunt_admins where user_id=(select auth.uid())))
with check (exists (select 1 from public.hunt_admins where user_id=(select auth.uid())));

create function public.hunt_touch_draft() returns trigger language plpgsql security invoker set search_path='' as $$
begin
  new.revision := old.revision + 1;
  new.updated_at := now();
  return new;
end;
$$;
revoke execute on function public.hunt_touch_draft() from public, anon, authenticated;
create trigger hunt_draft_revision before update on public.hunt_event_drafts for each row execute function public.hunt_touch_draft();

-- Atomically create one series plus independent draft occurrences. No clues are inherited.
create function public.hunt_create_series(p_title text,p_town text,p_first_date date,p_start_time time,
  p_recurrence text,p_interval_days integer,p_count integer,p_max_teams integer,p_min_players integer,p_max_players integer,p_prize_pence integer)
returns uuid language plpgsql security invoker set search_path='' as $$
declare v_series uuid; v_count integer; v_date date; i integer;
begin
  if auth.uid() is null or not exists (select 1 from public.hunt_admins where user_id=auth.uid()) then
    raise exception 'Administrator permission required' using errcode='42501';
  end if;
  if p_count is null or p_count not between 1 and 24 then raise exception 'Choose between 1 and 24 dates'; end if;
  if p_recurrence is null or p_recurrence not in ('once','weekly','monthly','custom') then raise exception 'Invalid recurrence'; end if;
  v_count := case when p_recurrence='once' then 1 else p_count end;
  insert into public.hunt_series(title,town,recurrence,interval_days,first_date,start_time)
    values(p_title,p_town,p_recurrence,p_interval_days,p_first_date,p_start_time) returning id into v_series;
  for i in 0..v_count-1 loop
    v_date := case p_recurrence when 'weekly' then p_first_date + i*7 when 'monthly' then (p_first_date + make_interval(months=>i))::date when 'custom' then p_first_date + i*p_interval_days else p_first_date end;
    insert into public.hunt_event_drafts(series_id,title,town,event_date,start_time,max_teams,min_players,max_players,prize_pence,checkpoints)
      values(v_series,p_title,p_town,v_date,p_start_time,p_max_teams,p_min_players,p_max_players,p_prize_pence,'[]'::jsonb);
  end loop;
  return v_series;
end;
$$;
revoke execute on function public.hunt_create_series(text,text,date,time,text,integer,integer,integer,integer,integer,integer) from public, anon;
grant execute on function public.hunt_create_series(text,text,date,time,text,integer,integer,integer,integer,integer,integer) to authenticated;
