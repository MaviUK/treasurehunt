-- Server-authoritative, free practice gameplay. Exact player coordinates are never stored.
create table hunt_private.games (
 event_id uuid primary key references public.hunt_practice_lobbies(event_id),
 started_at timestamptz not null default clock_timestamp(),
 source_revision integer not null,
 checkpoint_count integer not null check(checkpoint_count between 1 and 100)
);
create table hunt_private.game_points (
 event_id uuid not null references hunt_private.games(event_id),
 ordinal integer not null, name text not null, clue text not null,
 latitude double precision not null, longitude double precision not null,
 radius integer not null, capacity integer not null, challenges jsonb not null,
 primary key(event_id,ordinal)
);
create table hunt_private.game_teams (
 event_id uuid not null references hunt_private.games(event_id),
 team_id uuid not null references public.hunt_teams(id),
 finished_at timestamptz, primary key(event_id,team_id)
);
create table hunt_private.game_visits (
 id uuid primary key default gen_random_uuid(), event_id uuid not null, team_id uuid not null,
 point integer not null, step integer not null, assigned_at timestamptz not null default clock_timestamp(),
 completed_at timestamptz, challenge_index integer not null default 0,
 wrong_attempts integer not null default 0, last_wrong_at timestamptz,
 foreign key(event_id,team_id) references hunt_private.game_teams(event_id,team_id),
 foreign key(event_id,point) references hunt_private.game_points(event_id,ordinal),
 unique(event_id,team_id,point), unique(event_id,team_id,step)
);
create unique index game_one_active_visit on hunt_private.game_visits(event_id,team_id) where completed_at is null;
create index game_point_load on hunt_private.game_visits(event_id,point) where completed_at is null;
create table hunt_private.game_devices (
 event_id uuid not null references hunt_private.games(event_id), user_id uuid not null references auth.users(id),
 device_id uuid not null, primary key(event_id,user_id), unique(event_id,device_id)
);
create table hunt_private.game_checkins (
 visit_id uuid not null references hunt_private.game_visits(id), user_id uuid not null references auth.users(id),
 checked_at timestamptz not null, distance_m integer not null, accuracy_m integer not null,
 suspicious boolean not null default false, primary key(visit_id,user_id)
);
alter table hunt_private.games enable row level security;
alter table hunt_private.game_points enable row level security;
alter table hunt_private.game_teams enable row level security;
alter table hunt_private.game_visits enable row level security;
alter table hunt_private.game_devices enable row level security;
alter table hunt_private.game_checkins enable row level security;
revoke all on all tables in schema hunt_private from public, anon, authenticated;

create function hunt_private.prevent_reopen() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.state='registration' and exists(select 1 from hunt_private.games where event_id=new.event_id) then
   raise exception 'A started practice hunt cannot reopen registration.';
 end if;
 return new;
end; $$;
create trigger hunt_prevent_game_reopen before update on public.hunt_practice_lobbies for each row execute function hunt_private.prevent_reopen();

create function hunt_private.start_game(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare d public.hunt_event_drafts; l public.hunt_practice_lobbies; p jsonb; c jsonb; n int:=0;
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
     if coalesce(c->>'type','') not in ('text','observation') or nullif(btrim(c->>'prompt'),'') is null or nullif(btrim(c->>'answer'),'') is null then raise exception 'Checkpoint % requires text or observation challenges with answers; QR and photo are not yet supported.',n; end if;
   end loop;
   insert into hunt_private.game_points values(p_event_id,n,p->>'name',p->>'clue',(p->>'latitude')::double precision,(p->>'longitude')::double precision,(p->>'radius')::int,(p->>'capacity')::int,p->'challenges');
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

create function hunt_private.distance_m(a double precision,b double precision,c double precision,d double precision) returns double precision language sql immutable set search_path='' as $$
 select 6371000 * 2 * asin(sqrt(least(1::double precision,greatest(0::double precision,
 sin(radians(c-a)/2)^2 + cos(radians(a))*cos(radians(c))*sin(radians(d-b)/2)^2))));
$$;
create function hunt_private.my_game(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); t hunt_private.game_teams; g hunt_private.games; v hunt_private.game_visits; p hunt_private.game_points; required int; checked int; self_checked boolean; c jsonb;
begin
 select gt.* into t from hunt_private.game_teams gt join public.hunt_team_members m on m.event_id=gt.event_id and m.team_id=gt.team_id where gt.event_id=p_event_id and m.user_id=u;
 if not found then return null; end if;
 select * into g from hunt_private.games where event_id=p_event_id;
 if t.finished_at is not null then return jsonb_build_object('finished',true,'finished_at',t.finished_at,'total',g.checkpoint_count,'completed',g.checkpoint_count); end if;
 select * into v from hunt_private.game_visits where event_id=p_event_id and team_id=t.team_id and completed_at is null;
 if not found then raise exception 'No active checkpoint.'; end if;
 select * into p from hunt_private.game_points where event_id=p_event_id and ordinal=v.point;
 select count(*) into required from public.hunt_team_members where event_id=p_event_id and team_id=t.team_id;
 select count(*),coalesce(bool_or(user_id=u),false) into checked,self_checked from hunt_private.game_checkins where visit_id=v.id and checked_at>=clock_timestamp()-interval '2 minutes';
 c:=p.challenges->v.challenge_index;
 return jsonb_build_object('finished',false,'visit_id',v.id,'clue',p.clue,'completed',v.step-1,'total',g.checkpoint_count,'required',required,'checked',checked,'self_checked',self_checked,'index',v.challenge_index,'challenge_count',jsonb_array_length(p.challenges),'challenge',case when checked=required then jsonb_build_object('prompt',c->>'prompt','instructions',c->>'instructions') else null end);
end; $$;

create function hunt_private.check_in(p_event_id uuid,p_visit_id uuid,p_lat double precision,p_lon double precision,p_accuracy double precision,p_sample_at timestamptz,p_device uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); v hunt_private.game_visits; p hunt_private.game_points; dist double precision; last_time timestamptz; prev hunt_private.game_points; suspicious boolean:=false; ts timestamptz:=clock_timestamp();
begin
 perform 1 from hunt_private.games where event_id=p_event_id for update;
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

create function hunt_private.answer_challenge(p_event_id uuid,p_visit_id uuid,p_index integer,p_answer text) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); v hunt_private.game_visits; p hunt_private.game_points; next_point int; expected text; required int; checked int;
begin
 perform 1 from hunt_private.games where event_id=p_event_id for update;
 select v0.* into v from hunt_private.game_visits v0 join public.hunt_team_members m on m.event_id=v0.event_id and m.team_id=v0.team_id where v0.id=p_visit_id and v0.event_id=p_event_id and v0.completed_at is null and m.user_id=u;
 if not found or p_index is distinct from v.challenge_index then raise exception 'Challenge changed; refresh your team.'; end if;
 select count(*) into required from public.hunt_team_members where event_id=p_event_id and team_id=v.team_id;
 select count(*) into checked from hunt_private.game_checkins where visit_id=v.id and checked_at>=clock_timestamp()-interval '2 minutes';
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

create function hunt_private.game_summary(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 if not exists(select 1 from public.hunt_admins where user_id=auth.uid()) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 select jsonb_build_object('started_at',g.started_at,'revision',g.source_revision,
 'teams',(select count(*) from hunt_private.game_teams where event_id=p_event_id),
 'finished',(select count(*) from hunt_private.game_teams where event_id=p_event_id and finished_at is not null),
 'flagged_checkins',(select count(*) from hunt_private.game_checkins ci join hunt_private.game_visits v on v.id=ci.visit_id where v.event_id=p_event_id and ci.suspicious),
 'points',(select jsonb_agg(jsonb_build_object('name',p.name,'capacity',p.capacity,'active',(select count(*) from hunt_private.game_visits v where v.event_id=p_event_id and v.point=p.ordinal and v.completed_at is null)) order by p.ordinal) from hunt_private.game_points p where p.event_id=p_event_id))
 into result from hunt_private.games g where g.event_id=p_event_id;
 return result;
end; $$;

create function public.hunt_start_game(p_event_id uuid) returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.start_game(p_event_id); $$;
create function public.hunt_my_game(p_event_id uuid) returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.my_game(p_event_id); $$;
create function public.hunt_game_check_in(p_event_id uuid,p_visit_id uuid,p_lat double precision,p_lon double precision,p_accuracy double precision,p_sample_at timestamptz,p_device uuid) returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.check_in(p_event_id,p_visit_id,p_lat,p_lon,p_accuracy,p_sample_at,p_device); $$;
create function public.hunt_game_answer(p_event_id uuid,p_visit_id uuid,p_index integer,p_answer text) returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.answer_challenge(p_event_id,p_visit_id,p_index,p_answer); $$;
create function public.hunt_game_summary(p_event_id uuid) returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.game_summary(p_event_id); $$;
revoke execute on function hunt_private.prevent_reopen(),hunt_private.distance_m(double precision,double precision,double precision,double precision) from public,anon,authenticated;
revoke execute on function hunt_private.start_game(uuid),hunt_private.my_game(uuid),hunt_private.check_in(uuid,uuid,double precision,double precision,double precision,timestamptz,uuid),hunt_private.answer_challenge(uuid,uuid,integer,text),hunt_private.game_summary(uuid) from public,anon;
grant execute on function hunt_private.start_game(uuid),hunt_private.my_game(uuid),hunt_private.check_in(uuid,uuid,double precision,double precision,double precision,timestamptz,uuid),hunt_private.answer_challenge(uuid,uuid,integer,text),hunt_private.game_summary(uuid) to authenticated;
revoke execute on function public.hunt_start_game(uuid),public.hunt_my_game(uuid),public.hunt_game_check_in(uuid,uuid,double precision,double precision,double precision,timestamptz,uuid),public.hunt_game_answer(uuid,uuid,integer,text),public.hunt_game_summary(uuid) from public,anon;
grant execute on function public.hunt_start_game(uuid),public.hunt_my_game(uuid),public.hunt_game_check_in(uuid,uuid,double precision,double precision,double precision,timestamptz,uuid),public.hunt_game_answer(uuid,uuid,integer,text),public.hunt_game_summary(uuid) to authenticated;
