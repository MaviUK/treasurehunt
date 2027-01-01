-- Practice lobby + multiplayer team registration. No payment, route, or location data.
create schema hunt_private;
revoke all on schema hunt_private from public, anon, authenticated;
grant usage on schema hunt_private to authenticated;

create table public.hunt_practice_lobbies (
  event_id uuid primary key references public.hunt_event_drafts(id),
  title text not null,
  town text not null,
  event_date date not null,
  start_time time not null,
  max_teams integer not null check (max_teams between 2 and 1000),
  min_players integer not null check (min_players between 2 and 20),
  max_players integer not null check (max_players between min_players and 20),
  state text not null check (state in ('registration','closed')),
  source_revision integer not null,
  created_at timestamptz not null default now()
);
alter table public.hunt_practice_lobbies enable row level security;
revoke all on public.hunt_practice_lobbies from anon, authenticated;
grant select on public.hunt_practice_lobbies to authenticated;
create policy "Signed-in players can view practice event metadata" on public.hunt_practice_lobbies for select to authenticated using (true);

create table public.hunt_teams (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.hunt_practice_lobbies(event_id),
  name text not null check (length(trim(name)) between 1 and 60),
  captain_id uuid not null references auth.users(id),
  invite_code text not null unique check (invite_code ~ '^[A-F0-9]{16}$'),
  locked_at timestamptz,
  created_at timestamptz not null default now(),
  unique(id,event_id)
);
create unique index hunt_team_name_per_event_idx on public.hunt_teams(event_id,lower(name));
create index hunt_team_captain_idx on public.hunt_teams(captain_id);
alter table public.hunt_teams enable row level security;
revoke all on public.hunt_teams from anon, authenticated;
-- No direct player SELECT/INSERT/UPDATE/DELETE: only checked RPCs below.

create table public.hunt_team_members (
  event_id uuid not null,
  user_id uuid not null references auth.users(id),
  team_id uuid not null,
  nickname text not null check (length(trim(nickname)) between 1 and 40),
  joined_at timestamptz not null default now(),
  primary key(event_id,user_id),
  foreign key(team_id,event_id) references public.hunt_teams(id,event_id) on delete cascade
);
create index hunt_members_team_idx on public.hunt_team_members(team_id,event_id);
create index hunt_members_user_idx on public.hunt_team_members(user_id);
alter table public.hunt_team_members enable row level security;
revoke all on public.hunt_team_members from anon, authenticated;

-- Internal helpers are not Data API endpoints. Every privileged operation checks caller identity.
create function hunt_private.require_player() returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
  if u is null or not exists(select 1 from auth.users where id=u and email_confirmed_at is not null) then
    raise exception 'Sign in with a confirmed email first.' using errcode='42501';
  end if;
  return u;
end;
$$;

create function hunt_private.set_practice_lobby(p_event_id uuid,p_open boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); d public.hunt_event_drafts; l public.hunt_practice_lobbies;
begin
  if u is null or not exists(select 1 from public.hunt_admins where user_id=u) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
  select * into d from public.hunt_event_drafts where id=p_event_id for update;
  if not found or d.state<>'draft' then raise exception 'Event draft is unavailable.'; end if;
  select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
  if not found then
    if not p_open then raise exception 'No practice lobby exists.'; end if;
    insert into public.hunt_practice_lobbies(event_id,title,town,event_date,start_time,max_teams,min_players,max_players,state,source_revision)
    values(d.id,d.title,d.town,d.event_date,d.start_time,d.max_teams,d.min_players,d.max_players,'registration',d.revision)
    returning * into l;
  else
    -- Preserve the registered event's rules snapshot. Never silently change team limits.
    update public.hunt_practice_lobbies set state=case when p_open then 'registration' else 'closed' end where event_id=p_event_id returning * into l;
  end if;
  return to_jsonb(l);
end;
$$;

create function hunt_private.create_team(p_event_id uuid,p_name text,p_nickname text) returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); l public.hunt_practice_lobbies; tid uuid; code text;
begin
  select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
  if not found or l.state<>'registration' then raise exception 'Registration is closed or unavailable.'; end if;
  if exists(select 1 from public.hunt_team_members where event_id=p_event_id and user_id=u) then raise exception 'You are already in a team for this event.'; end if;
  if (select count(*) from public.hunt_teams where event_id=p_event_id)>=l.max_teams then raise exception 'This practice event has reached its team limit.'; end if;
  if p_name is null or length(trim(p_name)) not between 1 and 60 or p_nickname is null or length(trim(p_nickname)) not between 1 and 40 then raise exception 'Enter a team name and player nickname.'; end if;
  code:=upper(substr(replace(gen_random_uuid()::text,'-',''),1,16));
  insert into public.hunt_teams(event_id,name,captain_id,invite_code) values(p_event_id,trim(p_name),u,code) returning id into tid;
  insert into public.hunt_team_members(event_id,user_id,team_id,nickname) values(p_event_id,u,tid,trim(p_nickname));
  return tid;
end;
$$;

create function hunt_private.join_team(p_event_id uuid,p_code text,p_nickname text) returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); l public.hunt_practice_lobbies; t public.hunt_teams;
begin
  select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
  if not found or l.state<>'registration' then raise exception 'Registration is closed or unavailable.'; end if;
  if exists(select 1 from public.hunt_team_members where event_id=p_event_id and user_id=u) then raise exception 'You are already in a team for this event.'; end if;
  if p_nickname is null or length(trim(p_nickname)) not between 1 and 40 then raise exception 'Enter a player nickname.'; end if;
  select * into t from public.hunt_teams where event_id=p_event_id and invite_code=upper(trim(p_code)) for update;
  if not found or t.locked_at is not null then raise exception 'Invite code is invalid or the team is locked.'; end if;
  if (select count(*) from public.hunt_team_members where team_id=t.id)>=l.max_players then raise exception 'This team is full.'; end if;
  insert into public.hunt_team_members(event_id,user_id,team_id,nickname) values(p_event_id,u,t.id,trim(p_nickname));
  return t.id;
end;
$$;

create function hunt_private.my_teams() returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); result jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',t.id,'event_id',l.event_id,'title',l.title,'town',l.town,'event_date',l.event_date,'start_time',l.start_time,
    'registration_state',l.state,'min_players',l.min_players,'max_players',l.max_players,'name',t.name,
    'is_captain',t.captain_id=u,'locked',t.locked_at is not null,
    'invite_code',case when t.captain_id=u and t.locked_at is null and l.state='registration' then t.invite_code else null end,
    'members',(select coalesce(jsonb_agg(jsonb_build_object('nickname',m.nickname,'is_self',m.user_id=u,'is_captain',m.user_id=t.captain_id) order by m.joined_at),'[]'::jsonb) from public.hunt_team_members m where m.team_id=t.id)
  ) order by l.event_date,l.start_time),'[]'::jsonb) into result
  from public.hunt_team_members own join public.hunt_teams t on t.id=own.team_id
  join public.hunt_practice_lobbies l on l.event_id=own.event_id where own.user_id=u;
  return result;
end;
$$;

create function hunt_private.lock_team(p_event_id uuid) returns boolean language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); l public.hunt_practice_lobbies; t public.hunt_teams; n integer;
begin
  select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
  if not found or l.state<>'registration' then raise exception 'Registration is closed or unavailable.'; end if;
  select * into t from public.hunt_teams where event_id=p_event_id and captain_id=u for update;
  if not found then raise exception 'Only the team captain can lock the roster.' using errcode='42501'; end if;
  if t.locked_at is not null then return true; end if;
  select count(*) into n from public.hunt_team_members where team_id=t.id;
  if n<l.min_players or n>l.max_players then raise exception 'Team needs between % and % members.',l.min_players,l.max_players; end if;
  update public.hunt_teams set locked_at=now() where id=t.id;
  return true;
end;
$$;

create function hunt_private.leave_team(p_event_id uuid) returns boolean language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); l public.hunt_practice_lobbies; t public.hunt_teams;
begin
  select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
  if not found or l.state<>'registration' then raise exception 'Registration is closed or unavailable.'; end if;
  select t0.* into t from public.hunt_teams t0 join public.hunt_team_members m on m.team_id=t0.id where m.event_id=p_event_id and m.user_id=u for update of t0;
  if not found then raise exception 'No team membership found.'; end if;
  if t.locked_at is not null then raise exception 'A locked roster cannot be changed.'; end if;
  if t.captain_id=u then
    if (select count(*) from public.hunt_team_members where team_id=t.id)>1 then raise exception 'Captain cannot leave while other players are still in the team.'; end if;
    delete from public.hunt_teams where id=t.id;
  else delete from public.hunt_team_members where event_id=p_event_id and user_id=u;
  end if;
  return true;
end;
$$;

create function hunt_private.practice_summary(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); result jsonb;
begin
  if u is null or not exists(select 1 from public.hunt_admins where user_id=u) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
  select jsonb_build_object('lobby',to_jsonb(l),'teams',coalesce(
    (select jsonb_agg(jsonb_build_object('name',t.name,'locked',t.locked_at is not null,'members',(select count(*) from public.hunt_team_members m where m.team_id=t.id)) order by t.created_at) from public.hunt_teams t where t.event_id=l.event_id),'[]'::jsonb))
  into result from public.hunt_practice_lobbies l where l.event_id=p_event_id;
  return result;
end;
$$;

-- Public RPCs are invoker wrappers. Only authenticated callers have EXECUTE.
create function public.hunt_set_practice_lobby(p_event_id uuid,p_open boolean) returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.set_practice_lobby(p_event_id,p_open); $$;
create function public.hunt_create_team(p_event_id uuid,p_name text,p_nickname text) returns uuid language sql security invoker set search_path='' as $$ select hunt_private.create_team(p_event_id,p_name,p_nickname); $$;
create function public.hunt_join_team(p_event_id uuid,p_code text,p_nickname text) returns uuid language sql security invoker set search_path='' as $$ select hunt_private.join_team(p_event_id,p_code,p_nickname); $$;
create function public.hunt_my_teams() returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.my_teams(); $$;
create function public.hunt_lock_team(p_event_id uuid) returns boolean language sql security invoker set search_path='' as $$ select hunt_private.lock_team(p_event_id); $$;
create function public.hunt_leave_team(p_event_id uuid) returns boolean language sql security invoker set search_path='' as $$ select hunt_private.leave_team(p_event_id); $$;
create function public.hunt_practice_summary(p_event_id uuid) returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.practice_summary(p_event_id); $$;

revoke execute on all functions in schema hunt_private from public, anon, authenticated;
grant execute on function hunt_private.set_practice_lobby(uuid,boolean),hunt_private.create_team(uuid,text,text),
 hunt_private.join_team(uuid,text,text),hunt_private.my_teams(),hunt_private.lock_team(uuid),hunt_private.leave_team(uuid),hunt_private.practice_summary(uuid) to authenticated;
revoke execute on function public.hunt_set_practice_lobby(uuid,boolean),public.hunt_create_team(uuid,text,text),public.hunt_join_team(uuid,text,text),
 public.hunt_my_teams(),public.hunt_lock_team(uuid),public.hunt_leave_team(uuid),public.hunt_practice_summary(uuid) from public, anon;
grant execute on function public.hunt_set_practice_lobby(uuid,boolean),public.hunt_create_team(uuid,text,text),public.hunt_join_team(uuid,text,text),
 public.hunt_my_teams(),public.hunt_lock_team(uuid),public.hunt_leave_team(uuid),public.hunt_practice_summary(uuid) to authenticated;
