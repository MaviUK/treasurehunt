-- Practice competition management: standings, control room and auditable review.
-- Cash competitions remain disabled. No new direct API access to private tables.
alter table hunt_private.games add column closed_at timestamptz, add column results_published_at timestamptz;
create table hunt_private.game_reviews (
 review_id bigint generated always as identity primary key,
 event_id uuid not null, team_id uuid not null,
 decision text not null check(decision in ('cleared','excluded','needs_review')),
 reason text not null check(length(btrim(reason)) between 3 and 500),
 reviewed_by uuid not null references auth.users(id),
 reviewed_at timestamptz not null default clock_timestamp(),
 foreign key(event_id,team_id) references hunt_private.game_teams(event_id,team_id)
);
create index game_reviews_team_latest on hunt_private.game_reviews(event_id,team_id,review_id desc);
create index game_reviews_reviewer on hunt_private.game_reviews(reviewed_by);
alter table hunt_private.game_reviews enable row level security;
revoke all on hunt_private.game_reviews from public,anon,authenticated;
revoke all on sequence hunt_private.game_reviews_review_id_seq from public,anon,authenticated;

-- Internal computation, not callable by application users.
create function hunt_private.team_progress(p_event_id uuid)
returns table(team_id uuid,name text,members bigint,completed bigint,total integer,
 finished_at timestamptz,elapsed_seconds bigint,assigned_point integer,assigned_at timestamptz,
 last_checkin timestamptz,fresh_members bigint,flagged bigint,wrong_attempts bigint,
 decision text,rank bigint)
language sql stable security invoker set search_path='' as $$
 with game as (select * from hunt_private.games where event_id=p_event_id),
 roster as (select m.team_id,count(*) as n from public.hunt_team_members m where m.event_id=p_event_id group by m.team_id),
 visits as (
  select v.team_id,count(*) filter(where v.completed_at is not null) as n,
   max(v.point) filter(where v.completed_at is null) as active_point,
   max(v.assigned_at) filter(where v.completed_at is null) as assigned_at,
   sum(v.wrong_attempts) as wrongs
  from hunt_private.game_visits v where v.event_id=p_event_id group by v.team_id
 ),
 checks as (
  select v.team_id,max(ci.checked_at) as last_seen,count(*) filter(where ci.suspicious) as flags,
   count(*) filter(where v.completed_at is null and ci.checked_at>=greatest(now()-interval '2 minutes',g.recheck_after) and g.closed_at is null and g.paused_at is null) as fresh
  from hunt_private.game_visits v join hunt_private.game_checkins ci on ci.visit_id=v.id cross join game g
  where v.event_id=p_event_id group by v.team_id
 ),
 base as (
  select t.team_id,pt.name,coalesce(r.n,0) as members,coalesce(v.n,0) as completed,g.checkpoint_count as total,
    t.finished_at,case when t.finished_at is not null then greatest(0,floor(extract(epoch from t.finished_at-g.started_at)))::bigint end as elapsed_seconds,
    case when g.closed_at is null then v.active_point end as assigned_point,
    case when g.closed_at is null then v.assigned_at end as assigned_at,
    c.last_seen as last_checkin,coalesce(c.fresh,0) as fresh_members,coalesce(c.flags,0) as flagged,coalesce(v.wrongs,0) as wrong_attempts,
    coalesce(rv.decision,case when coalesce(c.flags,0)>0 then 'needs_review' else 'unreviewed' end) as decision
  from hunt_private.game_teams t join public.hunt_teams pt on pt.id=t.team_id cross join game g
  left join roster r on r.team_id=t.team_id left join visits v on v.team_id=t.team_id left join checks c on c.team_id=t.team_id
  left join lateral (select a.decision from hunt_private.game_reviews a where a.event_id=t.event_id and a.team_id=t.team_id order by a.review_id desc limit 1) rv on true
  where t.event_id=p_event_id
 ),
 ranked as (
  select b.team_id,rank() over(order by b.finished_at) as rank from base b where b.finished_at is not null and b.decision<>'excluded'
 )
 select b.*,r.rank from base b left join ranked r on r.team_id=b.team_id;
$$;
revoke execute on function hunt_private.team_progress(uuid) from public,anon,authenticated;

create function hunt_private.leaderboard(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); own uuid; g hunt_private.games; result jsonb;
begin
 select gt.team_id into own from hunt_private.game_teams gt join public.hunt_team_members m on m.event_id=gt.event_id and m.team_id=gt.team_id where gt.event_id=p_event_id and m.user_id=u;
 if own is null then raise exception 'Only participating teams can see event standings.' using errcode='42501'; end if;
 select * into g from hunt_private.games where event_id=p_event_id;
 with ordered as (
  select p.*,row_number() over(order by case when p.decision='excluded' then 2 when p.finished_at is not null then 0 else 1 end,p.rank nulls last,p.completed desc,p.name,p.team_id) as display_order
  from hunt_private.team_progress(p_event_id) p
 )
 select jsonb_build_object('status',case when g.results_published_at is not null then 'published' when g.closed_at is not null then 'closed' when g.paused_at is not null then 'paused' else 'running' end,
 'total_teams',count(*),'finished_teams',count(*) filter(where finished_at is not null),'rows',coalesce(jsonb_agg(jsonb_build_object(
  'name',name,'is_self',team_id=own,'rank',rank,'completed',completed,'total',total,'elapsed_seconds',elapsed_seconds,
  'status',case when decision='excluded' then 'excluded' when finished_at is not null then 'finished' when g.closed_at is not null then 'incomplete' else 'playing' end
 ) order by display_order) filter(where display_order<=50 or team_id=own),'[]'::jsonb)) into result from ordered;
 return result;
end; $$;

create function hunt_private.game_control(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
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
 'checkpoint_count',g.checkpoint_count,'total_teams',count(*),'finished',count(*) filter(where finished_at is not null),
 'flagged_teams',count(*) filter(where flagged>0),'pending_finishers',count(*) filter(where finished_at is not null and decision='needs_review'),
 'excluded',count(*) filter(where decision='excluded'),
 'teams',coalesce(jsonb_agg(to_jsonb(progress) order by case when decision='excluded' then 2 when finished_at is not null then 0 else 1 end,rank nulls last,completed desc,name,team_id),'[]'::jsonb),
 'points',(select coalesce(jsonb_agg(to_jsonb(points) order by ordinal),'[]'::jsonb) from points))
 into result from progress;
 return result;
end; $$;

create function hunt_private.team_evidence(p_event_id uuid,p_team_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 if not exists(select 1 from public.hunt_admins where user_id=auth.uid()) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 if not exists(select 1 from hunt_private.game_teams where event_id=p_event_id and team_id=p_team_id) then raise exception 'Team not in this event.'; end if;
 select jsonb_build_object('team_id',t.id,'name',t.name,
 'visits',(select coalesce(jsonb_agg(jsonb_build_object('step',v.step,'name',p.name,'assigned_at',v.assigned_at,'completed_at',v.completed_at,'wrong_attempts',v.wrong_attempts,
  'checkins',(select coalesce(jsonb_agg(jsonb_build_object('nickname',m.nickname,'checked_at',ci.checked_at,'distance_m',ci.distance_m,'accuracy_m',ci.accuracy_m,'flagged',ci.suspicious) order by ci.checked_at,m.nickname),'[]'::jsonb)
    from hunt_private.game_checkins ci join public.hunt_team_members m on m.event_id=v.event_id and m.team_id=v.team_id and m.user_id=ci.user_id where ci.visit_id=v.id)) order by v.step),'[]'::jsonb)
  from hunt_private.game_visits v join hunt_private.game_points p on p.event_id=v.event_id and p.ordinal=v.point where v.event_id=p_event_id and v.team_id=p_team_id),
 'reviews',(select coalesce(jsonb_agg(jsonb_build_object('decision',a.decision,'reason',a.reason,'reviewed_at',a.reviewed_at) order by a.review_id desc),'[]'::jsonb) from hunt_private.game_reviews a where a.event_id=p_event_id and a.team_id=p_team_id))
 into result from public.hunt_teams t where t.id=p_team_id and t.event_id=p_event_id;
 return result;
end; $$;

create function hunt_private.close_game(p_event_id uuid) returns boolean language plpgsql security definer set search_path='' as $$
declare g hunt_private.games;
begin
 if not exists(select 1 from public.hunt_admins where user_id=auth.uid()) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 select * into g from hunt_private.games where event_id=p_event_id for update;
 if not found then raise exception 'Practice hunt not started.'; end if;
 if g.closed_at is not null then return true; end if;
 update hunt_private.games set closed_at=clock_timestamp(),paused_at=null where event_id=p_event_id;
 return true;
end; $$;

create function hunt_private.review_team(p_event_id uuid,p_team_id uuid,p_decision text,p_reason text) returns boolean language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); g hunt_private.games;
begin
 if not exists(select 1 from public.hunt_admins where user_id=u) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 select * into g from hunt_private.games where event_id=p_event_id for update;
 if not found or g.closed_at is null then raise exception 'Close the practice hunt before recording result decisions.'; end if;
 if g.results_published_at is not null then raise exception 'Published results are locked.'; end if;
 if not exists(select 1 from hunt_private.game_teams where event_id=p_event_id and team_id=p_team_id) then raise exception 'Team not in this event.'; end if;
 if p_decision is null or p_decision not in ('cleared','excluded','needs_review') or p_reason is null or length(btrim(p_reason)) not between 3 and 500 then raise exception 'Choose a decision and enter an audit reason (3–500 characters).'; end if;
 insert into hunt_private.game_reviews(event_id,team_id,decision,reason,reviewed_by) values(p_event_id,p_team_id,p_decision,btrim(p_reason),u);
 return true;
end; $$;

create function hunt_private.publish_results(p_event_id uuid) returns boolean language plpgsql security definer set search_path='' as $$
declare g hunt_private.games;
begin
 if not exists(select 1 from public.hunt_admins where user_id=auth.uid()) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 select * into g from hunt_private.games where event_id=p_event_id for update;
 if not found or g.closed_at is null then raise exception 'Close the practice hunt first.'; end if;
 if g.results_published_at is not null then return true; end if;
 if exists(select 1 from hunt_private.team_progress(p_event_id) p where p.finished_at is not null and p.decision='needs_review') then raise exception 'Review all flagged or pending finishers before publishing results.'; end if;
 update hunt_private.games set results_published_at=clock_timestamp() where event_id=p_event_id;
 return true;
end; $$;

-- The game-row lock serializes closing/publishing with check-in and answer mutations.
create or replace function hunt_private.pause_game(p_event_id uuid,p_pause boolean) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from public.hunt_admins where user_id=auth.uid()) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 if p_pause is null then raise exception 'Choose pause or resume.'; end if;
 perform 1 from hunt_private.games where event_id=p_event_id for update;
 if not found then raise exception 'Practice hunt not started.'; end if;
 if exists(select 1 from hunt_private.games where event_id=p_event_id and closed_at is not null) then raise exception 'Closed practice hunts cannot resume.'; end if;
 -- A pause invalidates prior attendance without rewriting the check-in audit record.
 update hunt_private.games set paused_at=case when p_pause then coalesce(paused_at,clock_timestamp()) else null end,
 recheck_after=case when not p_pause and paused_at is not null then clock_timestamp() else recheck_after end where event_id=p_event_id;
 return p_pause;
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
 return jsonb_build_object('finished',false,'visit_id',v.id,'clue',p.clue,'completed',v.step-1,'total',g.checkpoint_count,'required',required,'checked',checked,'self_checked',self_checked,'index',v.challenge_index,'challenge_count',jsonb_array_length(p.challenges),'challenge',case when checked=required then jsonb_build_object('prompt',c->>'prompt','instructions',c->>'instructions') else null end);
end; $$;
create or replace function hunt_private.check_in(p_event_id uuid,p_visit_id uuid,p_lat double precision,p_lon double precision,p_accuracy double precision,p_sample_at timestamptz,p_device uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); v hunt_private.game_visits; p hunt_private.game_points; dist double precision; last_time timestamptz; prev hunt_private.game_points; suspicious boolean:=false; ts timestamptz:=clock_timestamp();
begin
 perform 1 from hunt_private.games where event_id=p_event_id for update;
 if exists(select 1 from hunt_private.games where event_id=p_event_id and closed_at is not null) then raise exception 'Practice hunt has ended.'; end if;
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
 select jsonb_build_object('started_at',g.started_at,'revision',g.source_revision,'paused',g.paused_at is not null,'closed',g.closed_at is not null,'published',g.results_published_at is not null,
 'teams',(select count(*) from hunt_private.game_teams where event_id=p_event_id),
 'finished',(select count(*) from hunt_private.game_teams where event_id=p_event_id and finished_at is not null),
 'flagged_checkins',(select count(*) from hunt_private.game_checkins ci join hunt_private.game_visits v on v.id=ci.visit_id where v.event_id=p_event_id and ci.suspicious),
 'points',(select jsonb_agg(jsonb_build_object('name',p.name,'capacity',p.capacity,'active',(select count(*) from hunt_private.game_visits v where v.event_id=p_event_id and v.point=p.ordinal and v.completed_at is null and g.closed_at is null)) order by p.ordinal) from hunt_private.game_points p where p.event_id=p_event_id))
 into result from hunt_private.games g where g.event_id=p_event_id;
 return result;
end; $$;
-- Invoker wrappers expose only the checked, deliberately narrow RPCs.
create function public.hunt_leaderboard(p_event_id uuid) returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.leaderboard(p_event_id); $$;
create function public.hunt_game_control(p_event_id uuid) returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.game_control(p_event_id); $$;
create function public.hunt_team_evidence(p_event_id uuid,p_team_id uuid) returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.team_evidence(p_event_id,p_team_id); $$;
create function public.hunt_close_game(p_event_id uuid) returns boolean language sql security invoker set search_path='' as $$ select hunt_private.close_game(p_event_id); $$;
create function public.hunt_review_team(p_event_id uuid,p_team_id uuid,p_decision text,p_reason text) returns boolean language sql security invoker set search_path='' as $$ select hunt_private.review_team(p_event_id,p_team_id,p_decision,p_reason); $$;
create function public.hunt_publish_results(p_event_id uuid) returns boolean language sql security invoker set search_path='' as $$ select hunt_private.publish_results(p_event_id); $$;
revoke execute on function hunt_private.leaderboard(uuid),hunt_private.game_control(uuid),hunt_private.team_evidence(uuid,uuid),hunt_private.close_game(uuid),hunt_private.review_team(uuid,uuid,text,text),hunt_private.publish_results(uuid) from public,anon;
grant execute on function hunt_private.leaderboard(uuid),hunt_private.game_control(uuid),hunt_private.team_evidence(uuid,uuid),hunt_private.close_game(uuid),hunt_private.review_team(uuid,uuid,text,text),hunt_private.publish_results(uuid) to authenticated;
revoke execute on function public.hunt_leaderboard(uuid),public.hunt_game_control(uuid),public.hunt_team_evidence(uuid,uuid),public.hunt_close_game(uuid),public.hunt_review_team(uuid,uuid,text,text),public.hunt_publish_results(uuid) from public,anon;
grant execute on function public.hunt_leaderboard(uuid),public.hunt_game_control(uuid),public.hunt_team_evidence(uuid,uuid),public.hunt_close_game(uuid),public.hunt_review_team(uuid,uuid,text,text),public.hunt_publish_results(uuid) to authenticated;
