begin;
-- Synthetic admin and 200 participants, erased after the test.
insert into auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at)
select ('99999999-9999-4999-8999-'||lpad(i::text,12,'0'))::uuid,'authenticated','authenticated','hunt-test-'||i||'@example.invalid',now(),now(),now()
from generate_series(0,200) i;
insert into public.hunt_admins(user_id) values('99999999-9999-4999-8999-000000000000');
insert into public.hunt_series(id,title,town,recurrence,first_date,start_time,created_by)
values('99999999-0000-4000-8000-000000000001','Synthetic test','Test town','once','2027-01-02','12:00','99999999-9999-4999-8999-000000000000');
insert into public.hunt_event_drafts(id,series_id,title,town,event_date,start_time,created_by,min_players,max_players,checkpoints)
select '99999999-0000-4000-8000-000000000002','99999999-0000-4000-8000-000000000001','Synthetic test','Test town','2027-01-02','12:00','99999999-9999-4999-8999-000000000000',2,2,
jsonb_agg(jsonb_build_object('name','Point '||i,'clue','Clue '||i,'latitude',54.6,'longitude',-5.6+(i*0.001),'radius',40,'capacity',10,'challenges',jsonb_build_array(jsonb_build_object('type','text','prompt','Colour?','answer','green')))) from generate_series(1,10) i;
insert into public.hunt_practice_lobbies(event_id,title,town,event_date,start_time,max_teams,min_players,max_players,state,source_revision)
values('99999999-0000-4000-8000-000000000002','Synthetic test','Test town','2027-01-02','12:00',100,2,2,'registration',1);
insert into public.hunt_teams(id,event_id,name,captain_id,invite_code,locked_at)
select ('88888888-8888-4888-8888-'||lpad(i::text,12,'0'))::uuid,'99999999-0000-4000-8000-000000000002','Synthetic team '||i,('99999999-9999-4999-8999-'||lpad((i*2-1)::text,12,'0'))::uuid,lpad(upper(to_hex(i)),16,'0'),now() from generate_series(1,100) i;
insert into public.hunt_team_members(event_id,user_id,team_id,nickname)
select '99999999-0000-4000-8000-000000000002',('99999999-9999-4999-8999-'||lpad(i::text,12,'0'))::uuid,('88888888-8888-4888-8888-'||lpad(((i+1)/2)::text,12,'0'))::uuid,'Player '||i from generate_series(1,200) i;
set local role authenticated;
select set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000001',true);
do $$ begin
 begin perform public.hunt_start_game('99999999-0000-4000-8000-000000000002'); raise exception 'FAIL: nonadmin start'; exception when insufficient_privilege then null; end;
end $$;
select set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000000',true);
select public.hunt_start_game('99999999-0000-4000-8000-000000000002');
do $$ declare s jsonb; begin
 s:=public.hunt_game_summary('99999999-0000-4000-8000-000000000002');
 if (s->>'teams')::int<>100 or jsonb_array_length(s->'points')<>10 or exists(select 1 from jsonb_array_elements(s->'points') where (value->>'active')::int<>10) then raise exception 'FAIL: 100-team initial allocation'; end if;
 begin perform public.hunt_set_practice_lobby('99999999-0000-4000-8000-000000000002',true); raise exception 'FAIL reopen'; exception when others then if sqlerrm not like 'A started practice%' then raise; end if; end;
end $$;
select set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000001',true);
do $$
declare e uuid:='99999999-0000-4000-8000-000000000002'; g jsonb; v uuid; lon float8; seen text[]:='{}'; i int;
begin
 for i in 1..10 loop
   perform set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000001',true);
   g:=public.hunt_my_game(e); v:=(g->>'visit_id')::uuid;
   if g->'challenge'<>'null'::jsonb or g?'answer' or g?'latitude' or g?'name' or (g->>'clue')=any(seen) then raise exception 'FAIL clue privacy or repeat: %',g; end if;
   seen:=array_append(seen,g->>'clue');
   lon:=-5.6+(split_part(g->>'clue',' ',2)::int*0.001);
   if i=1 then
     begin perform public.hunt_game_answer(e,v,0,'green'); raise exception 'FAIL no checkins'; exception when others then if sqlerrm not like 'All team%' then raise; end if; end;
     begin perform public.hunt_game_check_in(e,v,0,0,5,clock_timestamp(),'77777777-7777-4777-8777-000000000001'); raise exception 'FAIL out of range'; exception when others then if sqlerrm not like 'Not inside%' then raise; end if; end;
     begin perform public.hunt_game_check_in(e,v,54.6,lon,5,clock_timestamp()-interval '3 minutes','77777777-7777-4777-8777-000000000001'); raise exception 'FAIL stale'; exception when others then if sqlerrm not like 'A fresh%' then raise; end if; end;
   end if;
   g:=public.hunt_game_check_in(e,v,54.6,lon,5,clock_timestamp(),'77777777-7777-4777-8777-000000000001');
   if (g->>'checked')::int<>1 or g->'challenge'<>'null'::jsonb then raise exception 'FAIL one checkin gate'; end if;
   perform set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000002',true);
   if i=1 then
     begin perform public.hunt_game_check_in(e,v,54.6,lon,5,clock_timestamp(),'77777777-7777-4777-8777-000000000001'); raise exception 'FAIL shared device'; exception when others then if sqlerrm not like 'Use your own%' then raise; end if; end;
   end if;
   g:=public.hunt_game_check_in(e,v,54.6,lon,5,clock_timestamp(),'77777777-7777-4777-8777-000000000002');
   if (g->>'checked')::int<>2 or g->'challenge'->>'prompt'<>'Colour?' or g->'challenge'?'answer' then raise exception 'FAIL unlocked prompt'; end if;
   if i=1 then
     g:=public.hunt_game_answer(e,v,0,'blue');
     if (g->>'correct')::boolean then raise exception 'FAIL wrong answer'; end if;
     begin perform public.hunt_game_answer(e,v,0,'green'); raise exception 'FAIL cooldown'; exception when others then if sqlerrm not like 'Wait five%' then raise; end if; end;
     -- Admin-only emergency pause, active check-ins invalidated on resume.
     begin perform public.hunt_pause_game(e,true); raise exception 'FAIL nonadmin pause'; exception when insufficient_privilege then null; end;
     perform set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000000',true);
     perform public.hunt_pause_game(e,true);
     perform set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000002',true);
     g:=public.hunt_my_game(e);
     if not (g->>'paused')::boolean or g?'clue' then raise exception 'FAIL pause hides route'; end if;
     begin perform public.hunt_game_check_in(e,v,54.6,lon,5,clock_timestamp(),'77777777-7777-4777-8777-000000000002'); raise exception 'FAIL paused check'; exception when others then if sqlerrm not like 'Practice hunt paused%' then raise; end if; end;
     begin perform public.hunt_game_answer(e,v,0,'green'); raise exception 'FAIL paused answer'; exception when others then if sqlerrm not like 'Practice hunt paused%' then raise; end if; end;
     perform set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000000',true);
     perform public.hunt_pause_game(e,false);
     perform set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000002',true);
     g:=public.hunt_my_game(e);
     if (g->>'checked')::int<>0 then raise exception 'FAIL fresh checks after resume'; end if;
     perform public.hunt_game_check_in(e,v,54.6,lon,5,clock_timestamp(),'77777777-7777-4777-8777-000000000002');
     perform set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000001',true);
     perform public.hunt_game_check_in(e,v,54.6,lon,5,clock_timestamp(),'77777777-7777-4777-8777-000000000001');
     perform pg_sleep(5.1);
   end if;
   g:=public.hunt_game_answer(e,v,0,' Green ');
   if not (g->>'correct')::boolean then raise exception 'FAIL correct answer'; end if;
 end loop;
 g:=public.hunt_my_game(e);
 if not (g->>'finished')::boolean or (g->>'completed')::int<>10 then raise exception 'FAIL finish'; end if;
 perform set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000000',true);
 if public.hunt_my_game(e) is not null then raise exception 'FAIL outsider read'; end if;
end $$;

-- Extend the 100-team gameplay fixture with standings and review cases.
reset role;
-- Make two additional completed synthetic teams tied on finish time, and a flagged first finisher.
update hunt_private.game_visits set completed_at=clock_timestamp() where event_id='99999999-0000-4000-8000-000000000002' and team_id in ('88888888-8888-4888-8888-000000000002','88888888-8888-4888-8888-000000000003');
insert into hunt_private.game_visits(event_id,team_id,point,step,completed_at)
select g.event_id,g.team_id,p.ordinal,(row_number() over(partition by g.team_id order by p.ordinal)+1)::int,clock_timestamp()
from hunt_private.game_teams g join hunt_private.game_points p on p.event_id=g.event_id
where g.event_id='99999999-0000-4000-8000-000000000002' and g.team_id in ('88888888-8888-4888-8888-000000000002','88888888-8888-4888-8888-000000000003')
and not exists(select 1 from hunt_private.game_visits v where v.event_id=g.event_id and v.team_id=g.team_id and v.point=p.ordinal);
update hunt_private.game_teams set finished_at=(select finished_at+interval '1 second' from hunt_private.game_teams where team_id='88888888-8888-4888-8888-000000000001') where event_id='99999999-0000-4000-8000-000000000002' and team_id in ('88888888-8888-4888-8888-000000000002','88888888-8888-4888-8888-000000000003');
update hunt_private.game_checkins ci set suspicious=true where ci.visit_id in (select v.id from hunt_private.game_visits v where v.event_id='99999999-0000-4000-8000-000000000002' and v.team_id='88888888-8888-4888-8888-000000000001' and v.step=1);
set local role authenticated;
select set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000001',true);
do $$
declare e uuid:='99999999-0000-4000-8000-000000000002'; b jsonb; r jsonb;
begin
 b:=public.hunt_leaderboard(e);
 if b->>'status'<>'running' or (b->>'total_teams')::int<>100 or (b->>'finished_teams')::int<>3 or jsonb_array_length(b->'rows')<>50 then raise exception 'FAIL leaderboard counts %',b; end if;
 if (b->'rows'->0->>'rank')::int<>1 or (b->'rows'->1->>'rank')::int<>2 or (b->'rows'->2->>'rank')::int<>2 or not (b->'rows'->0->>'is_self')::boolean then raise exception 'FAIL ranking/ties'; end if;
 for r in select value from jsonb_array_elements(b->'rows') loop
   if r?'team_id' or r?'assigned_point' or r?'flagged' or r?'decision' or r?'clue' or r?'latitude' or r?'nickname' then raise exception 'FAIL leaderboard private data'; end if;
 end loop;
 begin perform public.hunt_game_control(e); raise exception 'FAIL player control'; exception when insufficient_privilege then null; end;
 begin perform public.hunt_team_evidence(e,'88888888-8888-4888-8888-000000000001'); raise exception 'FAIL player evidence'; exception when insufficient_privilege then null; end;
 begin perform public.hunt_close_game(e); raise exception 'FAIL player close'; exception when insufficient_privilege then null; end;
 begin perform public.hunt_review_team(e,'88888888-8888-4888-8888-000000000001','cleared','test'); raise exception 'FAIL player review'; exception when insufficient_privilege then null; end;
 begin perform public.hunt_publish_results(e); raise exception 'FAIL player publish'; exception when insufficient_privilege then null; end;
 begin perform 1 from hunt_private.game_reviews; raise exception 'FAIL direct review access'; exception when insufficient_privilege then null; end;
 begin perform hunt_private.team_progress(e); raise exception 'FAIL direct progress access'; exception when insufficient_privilege then null; end;
 perform set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000200',true);
 b:=public.hunt_leaderboard(e); if not exists(select 1 from jsonb_array_elements(b->'rows') where (value->>'is_self')::boolean) then raise exception 'FAIL own team included'; end if;
 perform set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000000',true);
 begin perform public.hunt_leaderboard(e); raise exception 'FAIL outsider leaderboard'; exception when insufficient_privilege then null; end;
 b:=public.hunt_game_control(e);
 if (b->>'total_teams')::int<>100 or (b->>'finished')::int<>3 or (b->>'pending_finishers')::int<1 or jsonb_array_length(b->'points')<>10 or (select sum((value->>'assigned')::int) from jsonb_array_elements(b->'points'))<>97 then raise exception 'FAIL control room %',jsonb_build_object('finished',b->'finished','pending',b->'pending_finishers'); end if;
 b:=public.hunt_team_evidence(e,'88888888-8888-4888-8888-000000000001');
 if jsonb_array_length(b->'visits')<>10 or not (b->'visits'->0->'checkins'->0->>'flagged')::boolean then raise exception 'FAIL evidence'; end if;
 begin perform public.hunt_publish_results(e); raise exception 'FAIL publish before close'; exception when others then if sqlerrm not like 'Close the practice%' then raise; end if; end;
 begin perform public.hunt_review_team(e,'88888888-8888-4888-8888-000000000001','excluded','test'); raise exception 'FAIL review before close'; exception when others then if sqlerrm not like 'Close the practice%' then raise; end if; end;
 perform public.hunt_close_game(e);
 begin perform public.hunt_pause_game(e,false); raise exception 'FAIL resume closed'; exception when others then if sqlerrm not like 'Closed practice%' then raise; end if; end;
 begin perform public.hunt_publish_results(e); raise exception 'FAIL publish unresolved'; exception when others then if sqlerrm not like 'Review all%' then raise; end if; end;
 perform set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000200',true);
 b:=public.hunt_my_game(e);
 if not (b->>'closed')::boolean or b?'clue' or b?'visit_id' then raise exception 'FAIL closed clue'; end if;
 begin perform public.hunt_game_check_in(e,gen_random_uuid(),54.6,-5.6,5,clock_timestamp(),gen_random_uuid()); raise exception 'FAIL closed checkin'; exception when others then if sqlerrm not like 'Practice hunt has ended%' then raise; end if; end;
 begin perform public.hunt_game_answer(e,gen_random_uuid(),0,'green'); raise exception 'FAIL closed answer'; exception when others then if sqlerrm not like 'Practice hunt has ended%' then raise; end if; end;
 perform set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000000',true);
 perform public.hunt_review_team(e,'88888888-8888-4888-8888-000000000001','cleared','Synthetic review note');
 perform public.hunt_review_team(e,'88888888-8888-4888-8888-000000000001','excluded','Synthetic amended decision');
 b:=public.hunt_team_evidence(e,'88888888-8888-4888-8888-000000000001');
 if jsonb_array_length(b->'reviews')<>2 or b->'reviews'->0->>'decision'<>'excluded' then raise exception 'FAIL audit history'; end if;
 perform public.hunt_publish_results(e);
 begin perform public.hunt_review_team(e,'88888888-8888-4888-8888-000000000001','cleared','test'); raise exception 'FAIL change published'; exception when others then if sqlerrm not like 'Published results%' then raise; end if; end;
 perform set_config('request.jwt.claim.sub','99999999-9999-4999-8999-000000000001',true);
 b:=public.hunt_leaderboard(e);
 if b->>'status'<>'published' or (b->'rows'->0->>'rank')::int<>1 or (b->'rows'->1->>'rank')::int<>1 or not exists(select 1 from jsonb_array_elements(b->'rows') where value->>'status'='excluded' and (value->>'is_self')::boolean and value->'rank'='null'::jsonb) then raise exception 'FAIL official standings'; end if;
end $$;
reset role;
rollback;
select 'PASS: gameplay, 100 teams/10 locations, participant-only leaderboard, tied finish ranks, private control room, own team inclusion, closed-play gates, review audit, flagged finishers required, ranked exclusion and immutable published practice results.' as result;
