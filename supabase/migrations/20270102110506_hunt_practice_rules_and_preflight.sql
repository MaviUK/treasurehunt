-- Per-event practice rules and explicit individual acknowledgement.
alter table public.hunt_event_drafts add column additional_rules text not null default '' check(length(additional_rules)<=2000);
grant update(additional_rules) on public.hunt_event_drafts to authenticated;
-- Preserve any pre-migration lobby as legacy; every lobby created by the organiser RPC requires the new rules.
alter table public.hunt_practice_lobbies add column requires_rules_ack boolean not null default false,
 add column rules_text text not null default '' check(length(rules_text)<=4000),
 add column rules_version text not null default '',
 add constraint hunt_rules_snapshot_valid check(not requires_rules_ack or (rules_version ~ '^[0-9a-f]{64}$' and length(rules_text)>0));
create table hunt_private.rule_acknowledgements (
 event_id uuid not null references public.hunt_practice_lobbies(event_id),
 user_id uuid not null references auth.users(id),
 rules_version text not null check(rules_version ~ '^[0-9a-f]{64}$'),
 acknowledged_at timestamptz not null default clock_timestamp(),
 primary key(event_id,user_id)
);
create table hunt_private.practice_preflight (
 event_id uuid primary key references public.hunt_practice_lobbies(event_id),
 source_revision int not null,
 confirmed_by uuid not null references auth.users(id),
 confirmed_at timestamptz not null default clock_timestamp()
);
alter table hunt_private.rule_acknowledgements enable row level security;
alter table hunt_private.practice_preflight enable row level security;
revoke all on hunt_private.rule_acknowledgements,hunt_private.practice_preflight from public,anon,authenticated;

create function hunt_private.standard_practice_rules() returns text language sql immutable set search_path='' as $rules$
 select $text$This is a free practice hunt. No cash prizes or entry fees.
Stay together as a team and walk between checkpoints. Stop safely before using your phone. Follow road rules, respect other people and never enter unsafe or restricted areas.
Use your own signed-in phone. Every team member must check in personally. Do not fake GPS readings, share marker codes or answers with other teams, or interfere with checkpoints.
If the hunt pauses, ends, your connection is lost, or a location is unsafe, stop travelling and follow organiser instructions. Safety comes before finish times. You may stop participating at any time.
Finish times and checkpoint evidence are recorded by the server. Standings are provisional until the organiser reviews and publishes practice results. GPS readings, marker verification and suspicious activity flags are not conclusive proof of cheating.$text$::text;
$rules$;
revoke execute on function hunt_private.standard_practice_rules() from public,anon,authenticated;

create function hunt_private.acknowledge_rules(p_event_id uuid,p_rules_version text) returns boolean language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); l public.hunt_practice_lobbies;
begin
 select * into l from public.hunt_practice_lobbies where event_id=p_event_id for share;
 if not found or l.state<>'registration' then raise exception 'Registration is closed or unavailable.'; end if;
 if not l.requires_rules_ack then return true; end if;
 if p_rules_version is distinct from l.rules_version then raise exception 'Event rules changed. Refresh and read them before acknowledging.'; end if;
 insert into hunt_private.rule_acknowledgements(event_id,user_id,rules_version)
 values(p_event_id,u,l.rules_version) on conflict(event_id,user_id) do nothing;
 if not exists(select 1 from hunt_private.rule_acknowledgements where event_id=p_event_id and user_id=u and rules_version=l.rules_version) then raise exception 'Event rules acknowledgement does not match.'; end if;
 return true;
end; $$;

create function hunt_private.confirm_preflight(p_event_id uuid,p_revision integer,p_safe_route boolean,p_markers boolean,p_briefed boolean) returns boolean language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); d public.hunt_event_drafts; l public.hunt_practice_lobbies;
begin
 if u is null or not exists(select 1 from public.hunt_admins where user_id=u) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 if p_safe_route is distinct from true or p_markers is distinct from true or p_briefed is distinct from true then raise exception 'Confirm all practice safety checks before starting.'; end if;
 select * into d from public.hunt_event_drafts where id=p_event_id and state='draft' for update;
 if not found or d.revision is distinct from p_revision then raise exception 'Save and reload the current draft before confirming preflight.'; end if;
 select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
 if not found then raise exception 'Open a practice lobby first.'; end if;
 if exists(select 1 from hunt_private.games where event_id=p_event_id) then raise exception 'This practice hunt has already started.'; end if;
 insert into hunt_private.practice_preflight(event_id,source_revision,confirmed_by)
 values(p_event_id,d.revision,u) on conflict(event_id) do update set source_revision=excluded.source_revision,confirmed_by=excluded.confirmed_by,confirmed_at=clock_timestamp();
 return true;
end; $$;

create function public.hunt_acknowledge_rules(p_event_id uuid,p_rules_version text) returns boolean language sql security invoker set search_path='' as $$ select hunt_private.acknowledge_rules(p_event_id,p_rules_version); $$;
create function public.hunt_confirm_preflight(p_event_id uuid,p_revision integer,p_safe_route boolean,p_markers boolean,p_briefed boolean) returns boolean language sql security invoker set search_path='' as $$ select hunt_private.confirm_preflight(p_event_id,p_revision,p_safe_route,p_markers,p_briefed); $$;
revoke execute on function public.hunt_acknowledge_rules(uuid,text),public.hunt_confirm_preflight(uuid,integer,boolean,boolean,boolean),hunt_private.acknowledge_rules(uuid,text),hunt_private.confirm_preflight(uuid,integer,boolean,boolean,boolean) from public,anon;
grant execute on function public.hunt_acknowledge_rules(uuid,text),public.hunt_confirm_preflight(uuid,integer,boolean,boolean,boolean),hunt_private.acknowledge_rules(uuid,text),hunt_private.confirm_preflight(uuid,integer,boolean,boolean,boolean) to authenticated;


create or replace function hunt_private.set_practice_lobby(p_event_id uuid,p_open boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); d public.hunt_event_drafts; l public.hunt_practice_lobbies; rules text;
begin
  if u is null or not exists(select 1 from public.hunt_admins where user_id=u) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
  select * into d from public.hunt_event_drafts where id=p_event_id for update;
  if not found or d.state<>'draft' then raise exception 'Event draft is unavailable.'; end if;
  select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
  if not found then
    if not p_open then raise exception 'No practice lobby exists.'; end if;
    rules:=hunt_private.standard_practice_rules()||case when nullif(btrim(d.additional_rules),'') is not null then E'\n\nEvent-specific instructions:\n'||btrim(d.additional_rules) else '' end;
    insert into public.hunt_practice_lobbies(event_id,title,town,event_date,start_time,max_teams,min_players,max_players,state,source_revision,requires_rules_ack,rules_text,rules_version)
    values(d.id,d.title,d.town,d.event_date,d.start_time,d.max_teams,d.min_players,d.max_players,'registration',d.revision,true,rules,encode(sha256(convert_to(rules,'UTF8')),'hex'))
    returning * into l;
  else
    -- Preserve the registered event's rules snapshot. Never silently change team limits.
    update public.hunt_practice_lobbies set state=case when p_open then 'registration' else 'closed' end where event_id=p_event_id returning * into l;
  end if;
  return to_jsonb(l);
end;
$$;

create or replace function hunt_private.create_team(p_event_id uuid,p_name text,p_nickname text) returns uuid language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); l public.hunt_practice_lobbies; tid uuid; code text;
begin
  select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
  if not found or l.state<>'registration' then raise exception 'Registration is closed or unavailable.'; end if;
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
  if not found or l.state<>'registration' then raise exception 'Registration is closed or unavailable.'; end if;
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
  if not found or l.state<>'registration' then raise exception 'Registration is closed or unavailable.'; end if;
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

create or replace function hunt_private.start_game(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare d public.hunt_event_drafts; l public.hunt_practice_lobbies; p jsonb; c jsonb; n int:=0; idx int;
begin
 if not exists(select 1 from public.hunt_admins where user_id=auth.uid()) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 select * into d from public.hunt_event_drafts where id=p_event_id and state='draft' for update;
 if not found then raise exception 'Event draft not found.'; end if;
 select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
 if not found then raise exception 'Open a practice lobby and register teams first.'; end if;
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
     if coalesce(c->>'type','') not in ('text','observation','qr') or nullif(btrim(c->>'prompt'),'') is null or nullif(btrim(c->>'answer'),'') is null then raise exception 'Checkpoint % requires text, observation or QR challenges with answers; photo is not yet supported.',n; end if;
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
 insert into hunt_private.game_visits(event_id,team_id,point,step)
 select p_event_id,team_id,((row_number() over(order by team_id)-1)%n+1)::int,1
 from hunt_private.game_teams where event_id=p_event_id;
 return jsonb_build_object('teams',(select count(*) from hunt_private.game_teams where event_id=p_event_id),'checkpoints',n);
end; $$;

create or replace function hunt_private.practice_summary(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); result jsonb;
begin
  if u is null or not exists(select 1 from public.hunt_admins where user_id=u) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
  select jsonb_build_object('lobby',to_jsonb(l),'preflight',(select jsonb_build_object('revision',p.source_revision,'confirmed_at',p.confirmed_at) from hunt_private.practice_preflight p where p.event_id=p_event_id),'teams',coalesce(
    (select jsonb_agg(jsonb_build_object('name',t.name,'locked',t.locked_at is not null,'members',(select count(*) from public.hunt_team_members m where m.team_id=t.id),'acknowledged',(select count(*) from public.hunt_team_members m join hunt_private.rule_acknowledgements a on a.event_id=m.event_id and a.user_id=m.user_id and a.rules_version=l.rules_version where m.team_id=t.id)) order by t.created_at) from public.hunt_teams t where t.event_id=l.event_id),'[]'::jsonb))
  into result from public.hunt_practice_lobbies l where l.event_id=p_event_id;
  return result;
end;
$$;

create or replace function hunt_private.team_evidence(p_event_id uuid,p_team_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 if not exists(select 1 from public.hunt_admins where user_id=auth.uid()) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 if not exists(select 1 from hunt_private.game_teams where event_id=p_event_id and team_id=p_team_id) then raise exception 'Team not in this event.'; end if;
 select jsonb_build_object('team_id',t.id,'name',t.name,
 'visits',(select coalesce(jsonb_agg(jsonb_build_object('step',v.step,'name',p.name,'assigned_at',v.assigned_at,'completed_at',v.completed_at,'wrong_attempts',v.wrong_attempts,
  'checkins',(select coalesce(jsonb_agg(jsonb_build_object('nickname',m.nickname,'checked_at',ci.checked_at,'distance_m',ci.distance_m,'accuracy_m',ci.accuracy_m,'flagged',ci.suspicious) order by ci.checked_at,m.nickname),'[]'::jsonb)
    from hunt_private.game_checkins ci join public.hunt_team_members m on m.event_id=v.event_id and m.team_id=v.team_id and m.user_id=ci.user_id where ci.visit_id=v.id),
  'markers',(select coalesce(jsonb_agg(jsonb_build_object('challenge_index',mc.challenge_index,'nickname',mm.nickname,'accepted_at',mc.accepted_at) order by mc.challenge_index),'[]'::jsonb)
    from hunt_private.game_marker_claims mc join public.hunt_team_members mm on mm.event_id=v.event_id and mm.team_id=v.team_id and mm.user_id=mc.user_id where mc.visit_id=v.id)) order by v.step),'[]'::jsonb)
  from hunt_private.game_visits v join hunt_private.game_points p on p.event_id=v.event_id and p.ordinal=v.point where v.event_id=p_event_id and v.team_id=p_team_id),
 'rules_acknowledgements',(select coalesce(jsonb_agg(jsonb_build_object('nickname',m.nickname,'acknowledged_at',a.acknowledged_at) order by a.acknowledged_at),'[]'::jsonb) from public.hunt_team_members m join public.hunt_practice_lobbies l on l.event_id=m.event_id join hunt_private.rule_acknowledgements a on a.event_id=m.event_id and a.user_id=m.user_id and a.rules_version=l.rules_version where m.team_id=p_team_id and m.event_id=p_event_id),
 'reviews',(select coalesce(jsonb_agg(jsonb_build_object('decision',a.decision,'reason',a.reason,'reviewed_at',a.reviewed_at) order by a.review_id desc),'[]'::jsonb) from hunt_private.game_reviews a where a.event_id=p_event_id and a.team_id=p_team_id))
 into result from public.hunt_teams t where t.id=p_team_id and t.event_id=p_event_id;
 return result;
end; $$;

-- Public instructions are frozen as soon as registration opens; the private route remains editable until start.
create function hunt_private.prevent_rules_edit() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.additional_rules is distinct from old.additional_rules and exists(select 1 from public.hunt_practice_lobbies where event_id=old.id) then
   raise exception 'Practice rules are frozen once a lobby exists. Use a new event date for different registered rules.';
 end if;
 return new;
end; $$;
revoke execute on function hunt_private.prevent_rules_edit() from public,anon,authenticated;
create trigger hunt_prevent_rules_edit before update of additional_rules on public.hunt_event_drafts for each row execute function hunt_private.prevent_rules_edit();
