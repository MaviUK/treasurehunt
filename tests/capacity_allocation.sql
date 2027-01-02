begin;
-- Synthetic admin and 24 participants, erased after the test.
insert into auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at)
select ('55555555-9999-4999-8999-'||lpad(i::text,12,'0'))::uuid,'authenticated','authenticated','capacity-test-'||i||'@example.invalid',now(),now(),now()
from generate_series(0,24) i;
insert into public.hunt_admins(user_id) values('55555555-9999-4999-8999-000000000000');
insert into public.hunt_series(id,title,town,recurrence,first_date,start_time,created_by)
values('55555555-0000-4000-8000-000000000001','Synthetic test','Test town','once','2027-01-02','12:00','55555555-9999-4999-8999-000000000000');
insert into public.hunt_event_drafts(id,series_id,title,town,event_date,start_time,created_by,min_players,max_players,checkpoints)
select '55555555-0000-4000-8000-000000000002','55555555-0000-4000-8000-000000000001','Synthetic test','Test town','2027-01-02','12:00','55555555-9999-4999-8999-000000000000',2,2,
jsonb_agg(jsonb_build_object('name','Point '||i,'clue','Clue '||i,'latitude',54.6,'longitude',-5.6+(i*0.001),'radius',40,'capacity',(array[1,3,8])[i],'challenges',jsonb_build_array(jsonb_build_object('type','text','prompt','Colour?','answer','green')))) from generate_series(1,3) i;
insert into public.hunt_practice_lobbies(event_id,title,town,event_date,start_time,max_teams,min_players,max_players,state,source_revision)
values('55555555-0000-4000-8000-000000000002','Synthetic test','Test town','2027-01-02','12:00',100,2,2,'registration',1);
insert into public.hunt_teams(id,event_id,name,captain_id,invite_code,locked_at)
select ('44444444-8888-4888-8888-'||lpad(i::text,12,'0'))::uuid,'55555555-0000-4000-8000-000000000002','Synthetic team '||i,('55555555-9999-4999-8999-'||lpad((i*2-1)::text,12,'0'))::uuid,lpad(upper(to_hex(i)),16,'0'),now() from generate_series(1,12) i;
insert into public.hunt_team_members(event_id,user_id,team_id,nickname)
select '55555555-0000-4000-8000-000000000002',('55555555-9999-4999-8999-'||lpad(i::text,12,'0'))::uuid,('44444444-8888-4888-8888-'||lpad(((i+1)/2)::text,12,'0'))::uuid,'Player '||i from generate_series(1,24) i;

set local role authenticated;
select set_config('request.jwt.claim.sub','55555555-9999-4999-8999-000000000000',true);
select public.hunt_start_game('55555555-0000-4000-8000-000000000002');
do $$ declare r jsonb; begin
 r:=public.hunt_game_summary('55555555-0000-4000-8000-000000000002');
 if (r->>'teams')::int<>12 or (select array_agg((value->>'active')::int order by ord) from jsonb_array_elements(r->'points') with ordinality a(value,ord))<>array[1,3,8] then raise exception 'FAIL unequal capacity start %',r; end if;
 begin perform hunt_private.initial_slots('55555555-0000-4000-8000-000000000002',15);raise exception 'FAIL player internal slot access';exception when insufficient_privilege then null;end;
end $$;
reset role;
do $$ declare result int[];begin
 select array_agg(n::int order by ordinal) into result from (select p.ordinal,count(s.slot) as n from hunt_private.game_points p left join hunt_private.initial_slots('55555555-0000-4000-8000-000000000002',15) s on s.point=p.ordinal where p.event_id='55555555-0000-4000-8000-000000000002' group by p.ordinal) a;
 if result<>array[1,4,10] then raise exception 'FAIL fair excess allocation %',result;end if;
end $$;
select 'PASS: weighted initial allocation 12 teams over 1/3/8 preferred capacities; oversubscription 15 teams yields 1/4/10; internal function blocked' as result;
rollback;
