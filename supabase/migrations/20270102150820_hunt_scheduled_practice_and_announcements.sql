-- HuntLocal v0.12: optional server-enforced registration deadlines, planned starts and event-only organiser announcements.
alter table public.hunt_event_drafts add column registration_cutoff_minutes integer check(registration_cutoff_minutes between 5 and 10080);
grant update(registration_cutoff_minutes) on public.hunt_event_drafts to authenticated;
alter table public.hunt_practice_lobbies add column scheduled_start_at timestamptz, add column registration_closes_at timestamptz,
 add constraint hunt_schedule_pair check ((scheduled_start_at is null and registration_closes_at is null) or (scheduled_start_at is not null and registration_closes_at is not null and registration_closes_at<scheduled_start_at));

-- The clocks are frozen when a lobby opens. An organiser must still explicitly start.
create function hunt_private.freeze_schedule() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.hunt_practice_lobbies l where l.event_id=old.id)
 and (new.registration_cutoff_minutes is distinct from old.registration_cutoff_minutes
 or (old.registration_cutoff_minutes is not null and (new.event_date is distinct from old.event_date or new.start_time is distinct from old.start_time))) then
   raise exception 'The practice schedule is frozen after registration opens.';
 end if;
 return new;
end; $$;
revoke execute on function hunt_private.freeze_schedule() from public,anon,authenticated;
create trigger hunt_freeze_schedule before update of registration_cutoff_minutes,event_date,start_time on public.hunt_event_drafts for each row execute function hunt_private.freeze_schedule();

create function hunt_private.registration_state(l public.hunt_practice_lobbies) returns text language sql stable set search_path='' as $$
 select case when l.state='registration' and (l.registration_closes_at is null or l.registration_closes_at>statement_timestamp()) then 'registration' else 'closed' end;
$$;
revoke execute on function hunt_private.registration_state(public.hunt_practice_lobbies) from public,anon,authenticated;

create or replace function hunt_private.set_practice_lobby(p_event_id uuid,p_open boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); d public.hunt_event_drafts; l public.hunt_practice_lobbies; rules text; planned timestamptz; cutoff timestamptz; wall timestamp;
begin
  if u is null or not exists(select 1 from public.hunt_admins where user_id=u) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
  select * into d from public.hunt_event_drafts where id=p_event_id for update;
  if not found or d.state<>'draft' then raise exception 'Event draft is unavailable.'; end if;
  select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
  if not found then
    if not p_open then raise exception 'No practice lobby exists.'; end if;
    if d.registration_cutoff_minutes is not null then
      wall:=d.event_date+d.start_time;
      planned:=wall at time zone 'Europe/London';
      -- Reject nonexistent and ambiguous UK daylight-saving transition times.
      if planned at time zone 'Europe/London'<>wall or (planned-interval '1 hour') at time zone 'Europe/London'=wall then
        raise exception 'Choose an unambiguous UK start time outside the daylight-saving clock change.';
      end if;
      cutoff:=planned-make_interval(mins=>d.registration_cutoff_minutes);
      if cutoff<=clock_timestamp() then raise exception 'Registration deadline has already passed. Edit the draft schedule before opening.'; end if;
    end if;
    rules:=hunt_private.standard_practice_rules()||case when nullif(btrim(d.additional_rules),'') is not null then E'\n\nEvent-specific instructions:\n'||btrim(d.additional_rules) else '' end;
    insert into public.hunt_practice_lobbies(event_id,title,town,event_date,start_time,max_teams,min_players,max_players,state,source_revision,requires_rules_ack,rules_text,rules_version,scheduled_start_at,registration_closes_at)
    values(d.id,d.title,d.town,d.event_date,d.start_time,d.max_teams,d.min_players,d.max_players,'registration',d.revision,true,rules,encode(sha256(convert_to(rules,'UTF8')),'hex'),planned,cutoff)
    returning * into l;
  else
    if p_open and l.registration_closes_at<=clock_timestamp() then raise exception 'Scheduled registration deadline has passed; registration cannot reopen.'; end if;
    -- Preserve the registered event's rules snapshot. Never silently change team limits.
    update public.hunt_practice_lobbies set state=case when p_open then 'registration' else 'closed' end where event_id=p_event_id returning * into l;
  end if;
  return to_jsonb(l)||jsonb_build_object('state',hunt_private.registration_state(l));
end;
$$;

create or replace function hunt_private.create_team(p_event_id uuid,p_name text,p_nickname text) returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); l public.hunt_practice_lobbies; tid uuid; code text;
begin
  select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
  if not found or l.state<>'registration' or l.registration_closes_at<=clock_timestamp() then raise exception 'Registration is closed or unavailable.'; end if;
  if l.requires_rules_ack and not exists(select 1 from hunt_private.rule_acknowledgements a where a.event_id=p_event_id and a.user_id=u and a.rules_version=l.rules_version) then raise exception 'Read and acknowledge the event rules on your own phone first.'; end if;
  if exists(select 1 from public.hunt_team_members where event_id=p_event_id and user_id=u) then raise exception 'You are already in a team for this event.'; end if;
  if (select count(*) from public.hunt_teams where event_id=p_event_id)>=l.max_teams then raise exception 'This practice event has reached its team limit.'; end if;
  if p_name is null or length(trim(p_name)) not between 1 and 60 or p_nickname is null or length(trim(p_nickname)) not between 1 and 40 then raise exception 'Enter a team name and player nickname.'; end if;
  code:=upper(substr(replace(gen_random_uuid()::text,'-',''),1,16));
  insert into public.hunt_teams(event_id,name,captain_id,invite_code) values(p_event_id,trim(p_name),u,code) returning id into tid;
  insert into public.hunt_team_members(event_id,user_id,team_id,nickname) values(p_event_id,u,tid,trim(p_nickname));
  return tid;
end;
$$;

create or replace function hunt_private.join_team(p_event_id uuid,p_code text,p_nickname text) returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); l public.hunt_practice_lobbies; t public.hunt_teams;
begin
  select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
  if not found or l.state<>'registration' or l.registration_closes_at<=clock_timestamp() then raise exception 'Registration is closed or unavailable.'; end if;
  if l.requires_rules_ack and not exists(select 1 from hunt_private.rule_acknowledgements a where a.event_id=p_event_id and a.user_id=u and a.rules_version=l.rules_version) then raise exception 'Read and acknowledge the event rules on your own phone first.'; end if;
  if exists(select 1 from public.hunt_team_members where event_id=p_event_id and user_id=u) then raise exception 'You are already in a team for this event.'; end if;
  if p_nickname is null or length(trim(p_nickname)) not between 1 and 40 then raise exception 'Enter a player nickname.'; end if;
  select * into t from public.hunt_teams where event_id=p_event_id and invite_code=upper(trim(p_code)) for update;
  if not found or t.locked_at is not null then raise exception 'Invite code is invalid or the team is locked.'; end if;
  if (select count(*) from public.hunt_team_members where team_id=t.id)>=l.max_players then raise exception 'This team is full.'; end if;
  insert into public.hunt_team_members(event_id,user_id,team_id,nickname) values(p_event_id,u,t.id,trim(p_nickname));
  return t.id;
end;
$$;

create or replace function hunt_private.lock_team(p_event_id uuid) returns boolean language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); l public.hunt_practice_lobbies; t public.hunt_teams; n integer;
begin
  select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
  if not found or l.state<>'registration' or l.registration_closes_at<=clock_timestamp() then raise exception 'Registration is closed or unavailable.'; end if;
  select * into t from public.hunt_teams where event_id=p_event_id and captain_id=u for update;
  if not found then raise exception 'Only the team captain can lock the roster.' using errcode='42501'; end if;
  if t.locked_at is not null then return true; end if;
  select count(*) into n from public.hunt_team_members where team_id=t.id;
  if n<l.min_players or n>l.max_players then raise exception 'Team needs between % and % members.',l.min_players,l.max_players; end if;
  if l.requires_rules_ack and exists(select 1 from public.hunt_team_members m where m.team_id=t.id and not exists(select 1 from hunt_private.rule_acknowledgements a where a.event_id=m.event_id and a.user_id=m.user_id and a.rules_version=l.rules_version)) then raise exception 'Every member must acknowledge these event rules.'; end if;
  update public.hunt_teams set locked_at=now() where id=t.id;
  return true;
end;
$$;

create or replace function hunt_private.acknowledge_rules(p_event_id uuid,p_rules_version text) returns boolean language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); l public.hunt_practice_lobbies;
begin
 select * into l from public.hunt_practice_lobbies where event_id=p_event_id for share;
 if not found or l.state<>'registration' or l.registration_closes_at<=clock_timestamp() then raise exception 'Registration is closed or unavailable.'; end if;
 if not l.requires_rules_ack then return true; end if;
 if p_rules_version is distinct from l.rules_version then raise exception 'Event rules changed. Refresh and read them before acknowledging.'; end if;
 insert into hunt_private.rule_acknowledgements(event_id,user_id,rules_version)
 values(p_event_id,u,l.rules_version) on conflict(event_id,user_id) do nothing;
 if not exists(select 1 from hunt_private.rule_acknowledgements where event_id=p_event_id and user_id=u and rules_version=l.rules_version) then raise exception 'Event rules acknowledgement does not match.'; end if;
 return true;
end; $$;

create or replace function hunt_private.leave_team(p_event_id uuid) returns boolean language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); l public.hunt_practice_lobbies; t public.hunt_teams;
begin
  select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
  if not found or l.state<>'registration' or l.registration_closes_at<=clock_timestamp() then raise exception 'Registration is closed or unavailable.'; end if;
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

create or replace function hunt_private.start_game(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare d public.hunt_event_drafts; l public.hunt_practice_lobbies; p jsonb; c jsonb; n int:=0; idx int; photo_count int:=0;
begin
 if not exists(select 1 from public.hunt_admins where user_id=auth.uid()) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 select * into d from public.hunt_event_drafts where id=p_event_id and state='draft' for update;
 if not found then raise exception 'Event draft not found.'; end if;
 select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
 if not found then raise exception 'Open a practice lobby and register teams first.'; end if;
 if l.scheduled_start_at>clock_timestamp() then raise exception 'The scheduled start time has not arrived. Wait until the published UK start time.'; end if;
 if exists(select 1 from hunt_private.games where event_id=p_event_id) then raise exception 'This practice hunt has already started.'; end if;
 if l.requires_rules_ack and not exists(select 1 from hunt_private.practice_preflight pr where pr.event_id=p_event_id and pr.source_revision=d.revision) then raise exception 'Confirm the practice safety checklist for the current saved revision first.'; end if;
 if l.requires_rules_ack and exists(select 1 from public.hunt_team_members m join public.hunt_teams t on t.id=m.team_id where t.event_id=p_event_id and t.locked_at is not null and not exists(select 1 from hunt_private.rule_acknowledgements a where a.event_id=m.event_id and a.user_id=m.user_id and a.rules_version=l.rules_version)) then raise exception 'Every locked team member must acknowledge the event rules.'; end if;
 if jsonb_array_length(d.checkpoints)<1 then raise exception 'Add at least one location.'; end if;
 if not exists(select 1 from public.hunt_teams t where t.event_id=p_event_id and t.locked_at is not null and
 (select count(*) from public.hunt_team_members m where m.team_id=t.id) between l.min_players and l.max_players) then raise exception 'At least one eligible locked team is required.'; end if;
 insert into hunt_private.games(event_id,source_revision,checkpoint_count) values(p_event_id,d.revision,jsonb_array_length(d.checkpoints));
 for p in select value from jsonb_array_elements(d.checkpoints) loop
   n:=n+1;
   if nullif(btrim(p->>'name'),'') is null or nullif(btrim(p->>'clue'),'') is null
   or nullif(p->>'latitude','') is null or nullif(p->>'longitude','') is null
   or (p->>'latitude')::double precision not between -90 and 90 or (p->>'longitude')::double precision not between -180 and 180
   or p->>'radius' is null or (p->>'radius')::int not between 10 and 200
   or p->>'capacity' is null or (p->>'capacity')::int not between 1 and 1000
   or coalesce(jsonb_typeof(p->'challenges'),'')<>'array' then raise exception 'Checkpoint % needs a clue, valid coordinates, radius and capacity.',n; end if;
   if jsonb_array_length(p->'challenges') not between 1 and 20 then raise exception 'Checkpoint % needs 1–20 challenges.',n; end if;
   for c in select value from jsonb_array_elements(p->'challenges') loop
     if coalesce(c->>'type','') not in ('text','observation','qr','photo') or nullif(btrim(c->>'prompt'),'') is null or (c->>'type'<>'photo' and nullif(btrim(c->>'answer'),'') is null) then raise exception 'Checkpoint % needs a supported challenge and its required instructions or answer.',n; end if;
     if c->>'type'='photo' then photo_count:=photo_count+1; end if;
     if c->>'type'='qr' and c->>'answer' !~ '^HL-[0-9A-F]{24}$' then
       raise exception 'Checkpoint % requires a generated QR marker code.',n;
     end if;
   end loop;
   insert into hunt_private.game_points values(p_event_id,n,p->>'name',p->>'clue',(p->>'latitude')::double precision,(p->>'longitude')::double precision,(p->>'radius')::int,(p->>'capacity')::int,p->'challenges');
   idx:=0;
   for c in select value from jsonb_array_elements(p->'challenges') loop
     if c->>'type'='qr' then
       insert into hunt_private.game_marker_codes(code_hash,event_id,point,challenge_index)
       values(sha256(convert_to(c->>'answer','UTF8')),p_event_id,n,idx) on conflict(code_hash) do nothing;
       if not found then raise exception 'QR marker already used in a started event or another challenge. Generate a new code for checkpoint %.',n; end if;
     end if;
     idx:=idx+1;
   end loop;
 end loop;
 update public.hunt_practice_lobbies set state='closed' where event_id=p_event_id;
 insert into hunt_private.game_teams(event_id,team_id)
 select p_event_id,t.id from public.hunt_teams t where t.event_id=p_event_id and t.locked_at is not null and
 (select count(*) from public.hunt_team_members m where m.team_id=t.id) between l.min_players and l.max_players;
 if photo_count*(select count(*) from hunt_private.game_teams where event_id=p_event_id)>1000 then
   raise exception 'Photo practice is limited to 1,000 possible submissions per event. Reduce photo challenges or participating teams.';
 end if;
 insert into hunt_private.game_visits(event_id,team_id,point,step)
 select p_event_id,t.team_id,s.point,1
 from (select team_id,row_number() over(order by team_id)::int as slot from hunt_private.game_teams where event_id=p_event_id) t
 join hunt_private.initial_slots(p_event_id,(select count(*)::int from hunt_private.game_teams where event_id=p_event_id)) s on s.slot=t.slot;
 return jsonb_build_object('teams',(select count(*) from hunt_private.game_teams where event_id=p_event_id),'checkpoints',n);
end; $$;

-- An authoritative read returns the effective state without a cron job or state mutation.
create function hunt_private.player_lobbies() returns jsonb language plpgsql security definer set search_path='' as $$
begin
 perform hunt_private.require_player();
 return (select coalesce(jsonb_agg(to_jsonb(l)||jsonb_build_object('state',hunt_private.registration_state(l)) order by l.event_date,l.start_time),'[]'::jsonb) from public.hunt_practice_lobbies l);
end; $$;
create function public.hunt_player_lobbies() returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.player_lobbies(); $$;
revoke execute on function hunt_private.player_lobbies(),public.hunt_player_lobbies() from public,anon;
grant execute on function hunt_private.player_lobbies(),public.hunt_player_lobbies() to authenticated;

-- Announcements are private to actual registered members of the event, not all signed-in users.
create table hunt_private.event_announcements(
 id uuid primary key default gen_random_uuid(),
 event_id uuid not null references public.hunt_practice_lobbies(event_id),
 kind text not null check(kind in ('update','safety')),
 message text not null check(length(btrim(message)) between 3 and 500),
 sent_by uuid not null references auth.users(id),
 sent_at timestamptz not null default clock_timestamp(),
 unique(id,event_id)
);
create index hunt_event_announcements_event on hunt_private.event_announcements(event_id,sent_at desc,id);
create table hunt_private.announcement_acknowledgements(
 announcement_id uuid not null references hunt_private.event_announcements(id),
 user_id uuid not null references auth.users(id),
 acknowledged_at timestamptz not null default clock_timestamp(),
 primary key(announcement_id,user_id)
);
alter table hunt_private.event_announcements enable row level security;
alter table hunt_private.announcement_acknowledgements enable row level security;
revoke all on hunt_private.event_announcements,hunt_private.announcement_acknowledgements from public,anon,authenticated;

-- Internal projection used only after the enclosing RPC has authenticated and scoped its caller.
create function hunt_private.announcement_feed(p_event_id uuid,p_user uuid,p_admin boolean) returns jsonb language sql stable set search_path='' as $$
 select coalesce(jsonb_agg(item order by sent_at desc,id desc),'[]'::jsonb) from (
  select a.id,a.sent_at,jsonb_build_object('id',a.id,'kind',a.kind,'message',a.message,'sent_at',a.sent_at)
    ||case when p_admin then jsonb_build_object('acknowledged',(select count(*) from hunt_private.announcement_acknowledgements k join public.hunt_team_members m on m.user_id=k.user_id and m.event_id=a.event_id where k.announcement_id=a.id),'members',(select count(*) from public.hunt_team_members m where m.event_id=a.event_id))
      else jsonb_build_object('acknowledged',exists(select 1 from hunt_private.announcement_acknowledgements k where k.announcement_id=a.id and k.user_id=p_user)) end as item
  from hunt_private.event_announcements a where a.event_id=p_event_id
  order by a.sent_at desc,a.id desc limit 100
 ) feed;
$$;
revoke execute on function hunt_private.announcement_feed(uuid,uuid,boolean) from public,anon,authenticated;

create function hunt_private.post_announcement(p_event_id uuid,p_kind text,p_message text) returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); g hunt_private.games; ident uuid;
begin
 if u is null or not exists(select 1 from public.hunt_admins where user_id=u) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 if p_kind is null or p_kind not in ('update','safety') or p_message is null or length(btrim(p_message)) not between 3 and 500 then raise exception 'Choose a message type and enter 3–500 characters.'; end if;
 perform 1 from public.hunt_practice_lobbies where event_id=p_event_id for update;
 if not found then raise exception 'Open the practice lobby before sending an announcement.'; end if;
 select * into g from hunt_private.games where event_id=p_event_id for update;
 if found and g.results_published_at is not null then raise exception 'This event is published and locked.'; end if;
 if p_kind='safety' then
   if g.event_id is null or g.closed_at is not null then raise exception 'Safety pause alerts require an active hunt.'; end if;
   perform hunt_private.pause_game(p_event_id,true);
 end if;
 if (select count(*) from hunt_private.event_announcements where event_id=p_event_id)>=100 then raise exception 'This event has reached its announcement limit.'; end if;
 -- Repeated identical text in a short period is almost certainly a retried request.
 select id into ident from hunt_private.event_announcements where event_id=p_event_id and sent_by=u and kind=p_kind and message=btrim(p_message) and sent_at>clock_timestamp()-interval '30 seconds' order by sent_at desc limit 1;
 if ident is not null then return ident; end if;
 insert into hunt_private.event_announcements(event_id,kind,message,sent_by) values(p_event_id,p_kind,btrim(p_message),u) returning id into ident;
 return ident;
end; $$;

create function hunt_private.ack_announcement(p_event_id uuid,p_announcement_id uuid) returns boolean language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player();
begin
 if not exists(select 1 from public.hunt_team_members where event_id=p_event_id and user_id=u)
 or not exists(select 1 from hunt_private.event_announcements where event_id=p_event_id and id=p_announcement_id) then raise exception 'Announcement not available to this account.' using errcode='42501'; end if;
 insert into hunt_private.announcement_acknowledgements(announcement_id,user_id) values(p_announcement_id,u) on conflict do nothing;
 return true;
end; $$;
create function public.hunt_post_announcement(p_event_id uuid,p_kind text,p_message text) returns uuid language sql security invoker set search_path='' as $$ select hunt_private.post_announcement(p_event_id,p_kind,p_message); $$;
create function public.hunt_ack_announcement(p_event_id uuid,p_announcement_id uuid) returns boolean language sql security invoker set search_path='' as $$ select hunt_private.ack_announcement(p_event_id,p_announcement_id); $$;
revoke execute on function hunt_private.post_announcement(uuid,text,text),hunt_private.ack_announcement(uuid,uuid),public.hunt_post_announcement(uuid,text,text),public.hunt_ack_announcement(uuid,uuid) from public,anon;
grant execute on function hunt_private.post_announcement(uuid,text,text),hunt_private.ack_announcement(uuid,uuid),public.hunt_post_announcement(uuid,text,text),public.hunt_ack_announcement(uuid,uuid) to authenticated;

create or replace function hunt_private.my_teams() returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); result jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',t.id,'event_id',l.event_id,'title',l.title,'town',l.town,'event_date',l.event_date,'start_time',l.start_time,
    'registration_state',hunt_private.registration_state(l),'scheduled_start_at',l.scheduled_start_at,'registration_closes_at',l.registration_closes_at,'announcements',hunt_private.announcement_feed(l.event_id,u,false),'min_players',l.min_players,'max_players',l.max_players,'name',t.name,
    'is_captain',t.captain_id=u,'locked',t.locked_at is not null,
    'invite_code',case when t.captain_id=u and t.locked_at is null and hunt_private.registration_state(l)='registration' then t.invite_code else null end,
    'members',(select coalesce(jsonb_agg(jsonb_build_object('nickname',m.nickname,'is_self',m.user_id=u,'is_captain',m.user_id=t.captain_id) order by m.joined_at),'[]'::jsonb) from public.hunt_team_members m where m.team_id=t.id)
  ) order by l.event_date,l.start_time),'[]'::jsonb) into result
  from public.hunt_team_members own join public.hunt_teams t on t.id=own.team_id
  join public.hunt_practice_lobbies l on l.event_id=own.event_id where own.user_id=u;
  return result;
end;
$$;

create or replace function hunt_private.practice_summary(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); result jsonb;
begin
  if u is null or not exists(select 1 from public.hunt_admins where user_id=u) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
  select jsonb_build_object('lobby',to_jsonb(l)||jsonb_build_object('state',hunt_private.registration_state(l)),'announcements',hunt_private.announcement_feed(l.event_id,u,true),'preflight',(select jsonb_build_object('revision',p.source_revision,'confirmed_at',p.confirmed_at) from hunt_private.practice_preflight p where p.event_id=p_event_id),'teams',coalesce(
    (select jsonb_agg(jsonb_build_object('name',t.name,'locked',t.locked_at is not null,'members',(select count(*) from public.hunt_team_members m where m.team_id=t.id),'acknowledged',(select count(*) from public.hunt_team_members m join hunt_private.rule_acknowledgements a on a.event_id=m.event_id and a.user_id=m.user_id and a.rules_version=l.rules_version where m.team_id=t.id)) order by t.created_at) from public.hunt_teams t where t.event_id=l.event_id),'[]'::jsonb))
  into result from public.hunt_practice_lobbies l where l.event_id=p_event_id;
  return result;
end;
$$;

create or replace function hunt_private.game_control(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare g hunt_private.games; result jsonb;
begin
 if not exists(select 1 from public.hunt_admins where user_id=auth.uid()) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 select * into g from hunt_private.games where event_id=p_event_id;
 if not found then return null; end if;
 with progress as materialized (select * from hunt_private.team_progress(p_event_id)),
 points as (
 select p.ordinal,p.name,p.capacity,count(t.team_id) as assigned,count(t.team_id) filter(where t.members>=2 and t.fresh_members=t.members) as checked_in_teams,
 coalesce(sum(t.fresh_members),0) as fresh_members
 from hunt_private.game_points p left join progress t on t.assigned_point=p.ordinal where p.event_id=p_event_id group by p.ordinal,p.name,p.capacity
 )
 select jsonb_build_object('started_at',g.started_at,'closed_at',g.closed_at,'published_at',g.results_published_at,'paused',g.paused_at is not null,
 'status',case when g.results_published_at is not null then 'published' when g.closed_at is not null then 'closed' when g.paused_at is not null then 'paused' else 'running' end,
 'announcements',hunt_private.announcement_feed(p_event_id,auth.uid(),true),'checkpoint_count',g.checkpoint_count,'total_teams',count(*),'finished',count(*) filter(where finished_at is not null),
 'flagged_teams',count(*) filter(where flagged>0),'pending_finishers',count(*) filter(where finished_at is not null and decision='needs_review'),
 'excluded',count(*) filter(where decision='excluded'),
 'submitted_photos',(select count(*) from hunt_private.game_photos ph where ph.event_id=p_event_id and ph.submitted_at is not null),
 'photo_files',(select count(*) from hunt_private.game_photos ph join storage.objects o on o.bucket_id='huntlocal-practice-photos' and o.name=ph.object_name where ph.event_id=p_event_id),
 'teams',coalesce(jsonb_agg(to_jsonb(progress) order by case when decision='excluded' then 2 when finished_at is not null then 0 else 1 end,rank nulls last,completed desc,name,team_id),'[]'::jsonb),
 'points',(select coalesce(jsonb_agg(to_jsonb(points) order by ordinal),'[]'::jsonb) from points))
 into result from progress;
 return result;
end; $$;
