-- Allocate the first clue by each point's preferred capacity. With equal
-- capacities, allocation remains even. The first total-capacity slots never oversubscribe a point.
create function hunt_private.initial_slots(p_event_id uuid,p_team_count int) returns table(slot int,point int)
language sql stable set search_path='' as $$
 select row_number() over(order by s.n::numeric/p.capacity,p.ordinal)::int,p.ordinal
 from hunt_private.game_points p cross join lateral generate_series(1,p_team_count) s(n)
 where p.event_id=p_event_id
 order by s.n::numeric/p.capacity,p.ordinal limit p_team_count;
$$;
revoke execute on function hunt_private.initial_slots(uuid,int) from public,anon,authenticated;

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
 select p_event_id,t.team_id,s.point,1
 from (select team_id,row_number() over(order by team_id)::int as slot from hunt_private.game_teams where event_id=p_event_id) t
 join hunt_private.initial_slots(p_event_id,(select count(*)::int from hunt_private.game_teams where event_id=p_event_id)) s on s.slot=t.slot;
 return jsonb_build_object('teams',(select count(*) from hunt_private.game_teams where event_id=p_event_id),'checkpoints',n);
end; $$;

create or replace function hunt_private.answer_challenge(p_event_id uuid,p_visit_id uuid,p_index integer,p_answer text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); v hunt_private.game_visits; p hunt_private.game_points; next_point int; expected text; challenge_type text; required int; checked int;
begin
 perform 1 from hunt_private.games where event_id=p_event_id for update;
 if exists(select 1 from hunt_private.games where event_id=p_event_id and closed_at is not null) then raise exception 'Practice hunt has ended.'; end if;
 if exists(select 1 from hunt_private.games where event_id=p_event_id and paused_at is not null) then raise exception 'Practice hunt paused. Wait for organiser instructions.'; end if;
 select v0.* into v from hunt_private.game_visits v0 join public.hunt_team_members m on m.event_id=v0.event_id and m.team_id=v0.team_id where v0.id=p_visit_id and v0.event_id=p_event_id and v0.completed_at is null and m.user_id=u;
 if not found or p_index is distinct from v.challenge_index then raise exception 'Challenge changed; refresh your team.'; end if;
 select count(*) into required from public.hunt_team_members where event_id=p_event_id and team_id=v.team_id;
 select count(*) into checked from hunt_private.game_checkins where visit_id=v.id and checked_at>=greatest(clock_timestamp()-interval '2 minutes',(select recheck_after from hunt_private.games where event_id=p_event_id));
 if required<2 or checked<>required then raise exception 'All team members must check in within the last two minutes.'; end if;
 if p_answer is null or length(btrim(p_answer)) not between 1 and 500 then raise exception 'Enter an answer of 1–500 characters.'; end if;
 if v.last_wrong_at>clock_timestamp()-interval '5 seconds' then raise exception 'Wait five seconds before trying again.'; end if;
 select * into p from hunt_private.game_points where event_id=p_event_id and ordinal=v.point;
 expected:=p.challenges->v.challenge_index->>'answer';
 challenge_type:=p.challenges->v.challenge_index->>'type';
 if expected is null or (case when challenge_type='qr' then
    upper(regexp_replace(btrim(p_answer),'[[:space:]-]+','','g'))<>replace(expected,'-','')
    else lower(regexp_replace(btrim(p_answer),'\s+',' ','g'))<>lower(regexp_replace(btrim(expected),'\s+',' ','g')) end) then
   update hunt_private.game_visits set wrong_attempts=wrong_attempts+1,last_wrong_at=clock_timestamp() where id=v.id;
   return jsonb_build_object('correct',false);
 end if;
 if challenge_type='qr' then
    insert into hunt_private.game_marker_claims(visit_id,challenge_index,user_id)
    values(v.id,v.challenge_index,u);
 end if;
 if v.challenge_index+1<jsonb_array_length(p.challenges) then
   update hunt_private.game_visits set challenge_index=challenge_index+1,last_wrong_at=null where id=v.id;
 else
   update hunt_private.game_visits set completed_at=clock_timestamp() where id=v.id;
   select gp.ordinal into next_point from hunt_private.game_points gp where gp.event_id=p_event_id and not exists(select 1 from hunt_private.game_visits old where old.event_id=p_event_id and old.team_id=v.team_id and old.point=gp.ordinal)
   order by ((select count(*) from hunt_private.game_visits av where av.event_id=p_event_id and av.point=gp.ordinal and av.completed_at is null)+1)::numeric/gp.capacity,
   hunt_private.distance_m(p.latitude,p.longitude,gp.latitude,gp.longitude),gp.ordinal limit 1;
   if next_point is null then update hunt_private.game_teams set finished_at=clock_timestamp() where event_id=p_event_id and team_id=v.team_id;
   else insert into hunt_private.game_visits(event_id,team_id,point,step) values(p_event_id,v.team_id,next_point,v.step+1); end if;
 end if;
 return jsonb_build_object('correct',true);
end; $$;
