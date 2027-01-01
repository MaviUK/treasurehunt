-- Emergency pause: stop progression and hide the active clue while paused.
alter table hunt_private.games add column paused_at timestamptz, add column recheck_after timestamptz;
create function hunt_private.pause_game(p_event_id uuid,p_pause boolean) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from public.hunt_admins where user_id=auth.uid()) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 if p_pause is null then raise exception 'Choose pause or resume.'; end if;
 perform 1 from hunt_private.games where event_id=p_event_id for update;
 if not found then raise exception 'Practice hunt not started.'; end if;
 -- A pause invalidates prior attendance without rewriting the check-in audit record.
 update hunt_private.games set paused_at=case when p_pause then coalesce(paused_at,clock_timestamp()) else null end,
 recheck_after=case when not p_pause and paused_at is not null then clock_timestamp() else recheck_after end where event_id=p_event_id;
 return p_pause;
end; $$;
create function public.hunt_pause_game(p_event_id uuid,p_pause boolean) returns boolean language sql security invoker set search_path='' as $$ select hunt_private.pause_game(p_event_id,p_pause); $$;
revoke execute on function hunt_private.pause_game(uuid,boolean),public.hunt_pause_game(uuid,boolean) from public,anon;
grant execute on function hunt_private.pause_game(uuid,boolean),public.hunt_pause_game(uuid,boolean) to authenticated;
create or replace function hunt_private.my_game(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); t hunt_private.game_teams; g hunt_private.games; v hunt_private.game_visits; p hunt_private.game_points; required int; checked int; self_checked boolean; c jsonb;
begin
 select gt.* into t from hunt_private.game_teams gt join public.hunt_team_members m on m.event_id=gt.event_id and m.team_id=gt.team_id where gt.event_id=p_event_id and m.user_id=u;
 if not found then return null; end if;
 select * into g from hunt_private.games where event_id=p_event_id;
 if g.paused_at is not null then return jsonb_build_object('paused',true,'total',g.checkpoint_count,'finished',false); end if;
 if t.finished_at is not null then return jsonb_build_object('finished',true,'finished_at',t.finished_at,'total',g.checkpoint_count,'completed',g.checkpoint_count); end if;
 select * into v from hunt_private.game_visits where event_id=p_event_id and team_id=t.team_id and completed_at is null;
 if not found then raise exception 'No active checkpoint.'; end if;
 select * into p from hunt_private.game_points where event_id=p_event_id and ordinal=v.point;
 select count(*) into required from public.hunt_team_members where event_id=p_event_id and team_id=t.team_id;
 select count(*),coalesce(bool_or(user_id=u),false) into checked,self_checked from hunt_private.game_checkins where visit_id=v.id and checked_at>=greatest(clock_timestamp()-interval '2 minutes',g.recheck_after);
 c:=p.challenges->v.challenge_index;
 return jsonb_build_object('finished',false,'visit_id',v.id,'clue',p.clue,'completed',v.step-1,'total',g.checkpoint_count,'required',required,'checked',checked,'self_checked',self_checked,'index',v.challenge_index,'challenge_count',jsonb_array_length(p.challenges),'challenge',case when checked=required then jsonb_build_object('prompt',c->>'prompt','instructions',c->>'instructions') else null end);
end; $$;
create or replace function hunt_private.check_in(p_event_id uuid,p_visit_id uuid,p_lat double precision,p_lon double precision,p_accuracy double precision,p_sample_at timestamptz,p_device uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); v hunt_private.game_visits; p hunt_private.game_points; dist double precision; last_time timestamptz; prev hunt_private.game_points; suspicious boolean:=false; ts timestamptz:=clock_timestamp();
begin
 perform 1 from hunt_private.games where event_id=p_event_id for update;
 if exists(select 1 from hunt_private.games where event_id=p_event_id and paused_at is not null) then raise exception 'Practice hunt paused. Wait for organiser instructions.'; end if;
 select v0.* into v from hunt_private.game_visits v0 join public.hunt_team_members m on m.event_id=v0.event_id and m.team_id=v0.team_id where v0.id=p_visit_id and v0.event_id=p_event_id and v0.completed_at is null and m.user_id=u;
 if not found then raise exception 'This is not your current checkpoint.'; end if;
 select * into p from hunt_private.game_points where event_id=p_event_id and ordinal=v.point;
 if p_lat is null or p_lon is null or p_accuracy is null or p_sample_at is null or p_device is null
 or p_lat not between -90 and 90 or p_lon not between -180 and 180 or p_accuracy not between 1 and least(30,p.radius)
 or p_sample_at not between ts-interval '60 seconds' and ts+interval '15 seconds' then raise exception 'A fresh, accurate GPS fix is required. Try outdoors with precise location enabled.'; end if;
 dist:=hunt_private.distance_m(p_lat,p_lon,p.latitude,p.longitude);
 if dist+p_accuracy>p.radius then raise exception 'Not inside the checkpoint with sufficient accuracy. Follow the clue and try again.'; end if;
 if exists(select 1 from hunt_private.game_devices where event_id=p_event_id and ((user_id=u and device_id<>p_device) or (user_id<>u and device_id=p_device))) then raise exception 'Use your own original phone/browser for this event. Contact the organiser if you changed devices.'; end if;
 insert into hunt_private.game_devices values(p_event_id,u,p_device) on conflict(event_id,user_id) do nothing;
 select ci.checked_at into last_time from hunt_private.game_visits pv join hunt_private.game_checkins ci on ci.visit_id=pv.id and ci.user_id=u where pv.event_id=p_event_id and pv.team_id=v.team_id and pv.step=v.step-1;
 if found then
   select pp.* into prev from hunt_private.game_points pp join hunt_private.game_visits pv on pv.event_id=pp.event_id and pv.point=pp.ordinal where pv.event_id=p_event_id and pv.team_id=v.team_id and pv.step=v.step-1;
   suspicious:=greatest(0,hunt_private.distance_m(prev.latitude,prev.longitude,p.latitude,p.longitude)-prev.radius-p.radius)>12*greatest(1,extract(epoch from ts-last_time));
 end if;
 insert into hunt_private.game_checkins values(v.id,u,ts,round(dist)::int,ceil(p_accuracy)::int,suspicious)
 on conflict(visit_id,user_id) do update set checked_at=excluded.checked_at,distance_m=excluded.distance_m,accuracy_m=excluded.accuracy_m,suspicious=hunt_private.game_checkins.suspicious or excluded.suspicious;
 return hunt_private.my_game(p_event_id);
end; $$;
create or replace function hunt_private.answer_challenge(p_event_id uuid,p_visit_id uuid,p_index integer,p_answer text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); v hunt_private.game_visits; p hunt_private.game_points; next_point int; expected text; required int; checked int;
begin
 perform 1 from hunt_private.games where event_id=p_event_id for update;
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
 if lower(regexp_replace(btrim(p_answer),'\s+',' ','g'))<>lower(regexp_replace(btrim(expected),'\s+',' ','g')) then
   update hunt_private.game_visits set wrong_attempts=wrong_attempts+1,last_wrong_at=clock_timestamp() where id=v.id;
   return jsonb_build_object('correct',false);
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
create or replace function hunt_private.game_summary(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 if not exists(select 1 from public.hunt_admins where user_id=auth.uid()) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 select jsonb_build_object('started_at',g.started_at,'revision',g.source_revision,'paused',g.paused_at is not null,
 'teams',(select count(*) from hunt_private.game_teams where event_id=p_event_id),
 'finished',(select count(*) from hunt_private.game_teams where event_id=p_event_id and finished_at is not null),
 'flagged_checkins',(select count(*) from hunt_private.game_checkins ci join hunt_private.game_visits v on v.id=ci.visit_id where v.event_id=p_event_id and ci.suspicious),
 'points',(select jsonb_agg(jsonb_build_object('name',p.name,'capacity',p.capacity,'active',(select count(*) from hunt_private.game_visits v where v.event_id=p_event_id and v.point=p.ordinal and v.completed_at is null)) order by p.ordinal) from hunt_private.game_points p where p.event_id=p_event_id))
 into result from hunt_private.games g where g.event_id=p_event_id;
 return result;
end; $$;
