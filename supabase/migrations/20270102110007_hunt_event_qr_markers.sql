-- Event-specific physical marker checks, usable only after fresh whole-team GPS.
-- Codes are private draft/snapshot answers. A hash registry prevents reuse, even across concurrent starts.
create table hunt_private.game_marker_codes (
 code_hash bytea primary key,
 event_id uuid not null,
 point integer not null,
 challenge_index integer not null check(challenge_index between 0 and 19),
 foreign key(event_id,point) references hunt_private.game_points(event_id,ordinal),
 unique(event_id,point,challenge_index)
);
create table hunt_private.game_marker_claims (
 visit_id uuid not null references hunt_private.game_visits(id),
 challenge_index integer not null check(challenge_index between 0 and 19),
 user_id uuid not null references auth.users(id),
 accepted_at timestamptz not null default clock_timestamp(),
 primary key(visit_id,challenge_index)
);
alter table hunt_private.game_marker_codes enable row level security;
alter table hunt_private.game_marker_claims enable row level security;
revoke all on hunt_private.game_marker_codes,hunt_private.game_marker_claims from public,anon,authenticated;


create or replace function hunt_private.start_game(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare d public.hunt_event_drafts; l public.hunt_practice_lobbies; p jsonb; c jsonb; n int:=0; idx int;
begin
 if not exists(select 1 from public.hunt_admins where user_id=auth.uid()) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 select * into d from public.hunt_event_drafts where id=p_event_id and state='draft' for update;
 if not found then raise exception 'Event draft not found.'; end if;
 select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
 if not found then raise exception 'Open a practice lobby and register teams first.'; end if;
 if exists(select 1 from hunt_private.games where event_id=p_event_id) then raise exception 'This practice hunt has already started.'; end if;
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

create or replace function hunt_private.my_game(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); t hunt_private.game_teams; g hunt_private.games; v hunt_private.game_visits; p hunt_private.game_points; required int; checked int; self_checked boolean; c jsonb;
begin
 select gt.* into t from hunt_private.game_teams gt join public.hunt_team_members m on m.event_id=gt.event_id and m.team_id=gt.team_id where gt.event_id=p_event_id and m.user_id=u;
 if not found then return null; end if;
 select * into g from hunt_private.games where event_id=p_event_id;
 if t.finished_at is not null then return jsonb_build_object('finished',true,'finished_at',t.finished_at,'total',g.checkpoint_count,'completed',g.checkpoint_count,'closed',g.closed_at is not null,'published',g.results_published_at is not null); end if;
 if g.closed_at is not null then return jsonb_build_object('closed',true,'finished',false,'published',g.results_published_at is not null,'total',g.checkpoint_count,'completed',(select count(*) from hunt_private.game_visits where event_id=p_event_id and team_id=t.team_id and completed_at is not null)); end if;
 if g.paused_at is not null then return jsonb_build_object('paused',true,'total',g.checkpoint_count,'finished',false); end if;
 select * into v from hunt_private.game_visits where event_id=p_event_id and team_id=t.team_id and completed_at is null;
 if not found then raise exception 'No active checkpoint.'; end if;
 select * into p from hunt_private.game_points where event_id=p_event_id and ordinal=v.point;
 select count(*) into required from public.hunt_team_members where event_id=p_event_id and team_id=t.team_id;
 select count(*),coalesce(bool_or(user_id=u),false) into checked,self_checked from hunt_private.game_checkins where visit_id=v.id and checked_at>=greatest(clock_timestamp()-interval '2 minutes',g.recheck_after);
 c:=p.challenges->v.challenge_index;
 return jsonb_build_object('finished',false,'visit_id',v.id,'clue',p.clue,'completed',v.step-1,'total',g.checkpoint_count,'required',required,'checked',checked,'self_checked',self_checked,'index',v.challenge_index,'challenge_count',jsonb_array_length(p.challenges),'challenge',case when checked=required then jsonb_build_object('type',c->>'type','prompt',c->>'prompt','instructions',c->>'instructions') else null end);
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
   order by (select count(*) from hunt_private.game_visits av where av.event_id=p_event_id and av.point=gp.ordinal and av.completed_at is null)::numeric/gp.capacity,
   hunt_private.distance_m(p.latitude,p.longitude,gp.latitude,gp.longitude),gp.ordinal limit 1;
   if next_point is null then update hunt_private.game_teams set finished_at=clock_timestamp() where event_id=p_event_id and team_id=v.team_id;
   else insert into hunt_private.game_visits(event_id,team_id,point,step) values(p_event_id,v.team_id,next_point,v.step+1); end if;
 end if;
 return jsonb_build_object('correct',true);
end; $$;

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
 'reviews',(select coalesce(jsonb_agg(jsonb_build_object('decision',a.decision,'reason',a.reason,'reviewed_at',a.reviewed_at) order by a.review_id desc),'[]'::jsonb) from hunt_private.game_reviews a where a.event_id=p_event_id and a.team_id=p_team_id))
 into result from public.hunt_teams t where t.id=p_team_id and t.event_id=p_event_id;
 return result;
end; $$;
