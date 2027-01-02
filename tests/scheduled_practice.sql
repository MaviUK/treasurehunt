begin;
insert into auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at)
select ('88888888-8888-4888-8888-'||lpad(i::text,12,'0'))::uuid,'authenticated','authenticated','schedule-test-'||i||'@example.invalid',now(),now(),now() from generate_series(0,3) i;
insert into public.hunt_admins(user_id) values('88888888-8888-4888-8888-000000000000');
insert into public.hunt_series(id,title,town,recurrence,first_date,start_time,created_by)
values('88888888-0000-4000-8000-000000000001','Synthetic schedule test','Test town','once',current_date,'12:00','88888888-8888-4888-8888-000000000000');
insert into public.hunt_event_drafts(id,series_id,title,town,event_date,start_time,created_by,min_players,max_players,registration_cutoff_minutes,checkpoints)
select ('88888888-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,'88888888-0000-4000-8000-000000000001','Synthetic schedule test','Test town',
 ((clock_timestamp()+interval '2 hours') at time zone 'Europe/London')::date,((clock_timestamp()+interval '2 hours') at time zone 'Europe/London')::time,
 '88888888-8888-4888-8888-000000000000',2,2,30,
 jsonb_build_array(jsonb_build_object('name','Point A','clue','Private clue','latitude',54.6,'longitude',-5.6,'radius',40,'capacity',10,'challenges',jsonb_build_array(jsonb_build_object('type','text','prompt','Colour?','answer','green'))))
from generate_series(2,3) i;
set local role authenticated;
do $$ declare e uuid:='88888888-0000-4000-8000-000000000002'; other uuid:='88888888-0000-4000-8000-000000000003'; a uuid:='88888888-8888-4888-8888-000000000000';p1 uuid:='88888888-8888-4888-8888-000000000001';p2 uuid:='88888888-8888-4888-8888-000000000002';p3 uuid:='88888888-8888-4888-8888-000000000003';
 l jsonb; v text; code text; msg uuid; s jsonb; rev int;
begin
 perform set_config('request.jwt.claim.sub',a::text,true);
 l:=public.hunt_set_practice_lobby(e,true);v:=l->>'rules_version';
 if (l->>'scheduled_start_at')::timestamptz-(l->>'registration_closes_at')::timestamptz<>interval '30 minutes' then raise exception 'FAIL schedule snapshot';end if;
 begin update public.hunt_event_drafts set registration_cutoff_minutes=60 where id=e;raise exception 'FAIL editable schedule';exception when others then if sqlerrm not like 'The practice schedule is frozen%' then raise;end if;end;
 perform public.hunt_set_practice_lobby(other,true);
 msg:=public.hunt_post_announcement(e,'update','Synthetic briefing');
 if public.hunt_post_announcement(e,'update','Synthetic briefing')<>msg then raise exception 'FAIL duplicate retry';end if;
 begin perform public.hunt_post_announcement(e,'safety','Stop');raise exception 'FAIL prestart safety';exception when others then if sqlerrm not like 'Safety pause alerts require%' then raise;end if;end;
 perform set_config('request.jwt.claim.sub',p1::text,true);
 if public.hunt_player_lobbies()::text like '%Synthetic briefing%' then raise exception 'FAIL public announcement';end if;
 perform public.hunt_acknowledge_rules(e,v);perform public.hunt_create_team(e,'Test team','Captain');code:=public.hunt_my_teams()->0->>'invite_code';
 s:=public.hunt_my_teams()->0->'announcements';
 if jsonb_array_length(s)<>1 or (s->0->>'acknowledged')::boolean then raise exception 'FAIL team announcement';end if;
 perform public.hunt_ack_announcement(e,msg);perform public.hunt_ack_announcement(e,msg);
 if not (public.hunt_my_teams()->0->'announcements'->0->>'acknowledged')::boolean then raise exception 'FAIL ack';end if;
 begin perform public.hunt_post_announcement(e,'update','Unauthorised');raise exception 'FAIL player post';exception when insufficient_privilege then null;end;
 begin perform public.hunt_ack_announcement(other,msg);raise exception 'FAIL cross event ack';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub',p2::text,true);
 perform public.hunt_acknowledge_rules(e,v);perform public.hunt_join_team(e,code,'Mate');
 perform set_config('request.jwt.claim.sub',p1::text,true);perform public.hunt_lock_team(e);
 perform set_config('request.jwt.claim.sub',p3::text,true);
 begin perform public.hunt_ack_announcement(e,msg);raise exception 'FAIL nonmember ack';exception when insufficient_privilege then null;end;
 begin perform 1 from hunt_private.event_announcements;raise exception 'FAIL direct messages';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub',a::text,true);
 s:=public.hunt_practice_summary(e);
 if (s->'announcements'->0->>'acknowledged')::int<>1 or (s->'announcements'->0->>'members')::int<>2 then raise exception 'FAIL admin ack count';end if;
 select revision into rev from public.hunt_event_drafts where id=e;perform public.hunt_confirm_preflight(e,rev,true,true,true);
 begin perform public.hunt_start_game(e);raise exception 'FAIL early start';exception when others then if sqlerrm not like 'The scheduled start time has not arrived%' then raise;end if;end;
end $$;
reset role;
-- Simulate the server clock crossing registration deadline without waiting hours (rollback only).
update public.hunt_practice_lobbies set registration_closes_at=clock_timestamp()-interval '1 minute' where event_id='88888888-0000-4000-8000-000000000002';
set local role authenticated;
do $$ declare e uuid:='88888888-0000-4000-8000-000000000002'; a uuid:='88888888-8888-4888-8888-000000000000';p1 uuid:='88888888-8888-4888-8888-000000000001';p3 uuid:='88888888-8888-4888-8888-000000000003'; l jsonb;
begin
 perform set_config('request.jwt.claim.sub',p3::text,true);
 select x into l from jsonb_array_elements(public.hunt_player_lobbies()) x where x->>'event_id'=e::text;
 if l->>'state'<>'closed' then raise exception 'FAIL effective state';end if;
 begin perform public.hunt_create_team(e,'Late','Late');raise exception 'FAIL late team';exception when others then if sqlerrm not like 'Registration is closed%' then raise;end if;end;
 begin perform public.hunt_join_team(e,'BAD','Late');raise exception 'FAIL late join';exception when others then if sqlerrm not like 'Registration is closed%' then raise;end if;end;
 begin perform public.hunt_acknowledge_rules(e,l->>'rules_version');raise exception 'FAIL late rules';exception when others then if sqlerrm not like 'Registration is closed%' then raise;end if;end;
 perform set_config('request.jwt.claim.sub',p1::text,true);
 if public.hunt_my_teams()->0->>'registration_state'<>'closed' then raise exception 'FAIL own registration state';end if;
 begin perform public.hunt_lock_team(e);raise exception 'FAIL late lock';exception when others then if sqlerrm not like 'Registration is closed%' then raise;end if;end;
 begin perform public.hunt_leave_team(e);raise exception 'FAIL late leave';exception when others then if sqlerrm not like 'Registration is closed%' then raise;end if;end;
 perform set_config('request.jwt.claim.sub',a::text,true);
 begin perform public.hunt_set_practice_lobby(e,true);raise exception 'FAIL reopen';exception when others then if sqlerrm not like 'Scheduled registration deadline%' then raise;end if;end;
end $$;
reset role;
update public.hunt_practice_lobbies set registration_closes_at=clock_timestamp()-interval '31 minutes',scheduled_start_at=clock_timestamp()-interval '1 minute' where event_id='88888888-0000-4000-8000-000000000002';
set local role authenticated;
do $$ declare e uuid:='88888888-0000-4000-8000-000000000002';a uuid:='88888888-8888-4888-8888-000000000000';p1 uuid:='88888888-8888-4888-8888-000000000001';s jsonb; ident uuid;
begin
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform public.hunt_start_game(e);
 ident:=public.hunt_post_announcement(e,'safety','Stop safely and await instructions');
 s:=public.hunt_game_control(e);
 if not (s->>'paused')::boolean or s->'announcements'->0->>'kind'<>'safety' then raise exception 'FAIL pause and alert';end if;
 perform set_config('request.jwt.claim.sub',p1::text,true);
 if not (public.hunt_my_game(e)->>'paused')::boolean then raise exception 'FAIL player pause';end if;
 perform public.hunt_ack_announcement(e,ident);
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform public.hunt_pause_game(e,false);
 if (public.hunt_game_control(e)->>'paused')::boolean then raise exception 'FAIL manual resume';end if;
 perform public.hunt_close_game(e);perform public.hunt_publish_results(e);
 begin perform public.hunt_post_announcement(e,'update','Late message');raise exception 'FAIL published message';exception when others then if sqlerrm not like 'This event is published%' then raise;end if;end;
end $$;
select 'PASS: scheduled deadline, immutable schedule, no early start, participant-only messages, individual acknowledgement, atomic safety pause, manual resume and publication lock' result;
rollback;
