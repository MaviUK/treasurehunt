begin;
-- Rollback-only fixture. No real emails, event locations or teams.
insert into auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at)
select ('77777777-7777-4777-8777-'||lpad(i::text,12,'0'))::uuid,'authenticated','authenticated','qr-test-'||i||'@example.invalid',now(),now(),now() from generate_series(0,2) i;
insert into public.hunt_admins(user_id) values('77777777-7777-4777-8777-000000000000');
insert into public.hunt_series(id,title,town,recurrence,first_date,start_time,created_by)
values('77777777-0000-4000-8000-000000000001','Synthetic QR test','Test town','once','2027-01-02','12:00','77777777-7777-4777-8777-000000000000');
insert into public.hunt_event_drafts(id,series_id,title,town,event_date,start_time,created_by,min_players,max_players,checkpoints)
select ('77777777-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,'77777777-0000-4000-8000-000000000001','Synthetic QR test','Test town',('2027-01-02'::date+i),'12:00','77777777-7777-4777-8777-000000000000',2,2,
jsonb_build_array(jsonb_build_object('name','Point A','clue','Clue A','latitude',54.6,'longitude',-5.6,'radius',40,'capacity',10,'challenges',jsonb_build_array(jsonb_build_object('type','qr','prompt','Find the marker','answer','HL-112233445566778899AABBCC'))))
from generate_series(2,3) i;
insert into public.hunt_practice_lobbies(event_id,title,town,event_date,start_time,max_teams,min_players,max_players,state,source_revision)
select id,title,town,event_date,start_time,100,2,2,'registration',1 from public.hunt_event_drafts where id in ('77777777-0000-4000-8000-000000000002','77777777-0000-4000-8000-000000000003');
insert into public.hunt_teams(id,event_id,name,captain_id,invite_code,locked_at)
select ('77777777-1111-4111-8111-'||lpad(i::text,12,'0'))::uuid,('77777777-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,'Synthetic QR Team','77777777-7777-4777-8777-000000000001',lpad(upper(to_hex(i)),16,'F'),now() from generate_series(2,3) i;
insert into public.hunt_team_members(event_id,user_id,team_id,nickname)
select ('77777777-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,('77777777-7777-4777-8777-'||lpad(j::text,12,'0'))::uuid,('77777777-1111-4111-8111-'||lpad(i::text,12,'0'))::uuid,'Player '||j from generate_series(2,3) i cross join generate_series(1,2) j;
set local role authenticated;
select set_config('request.jwt.claim.sub','77777777-7777-4777-8777-000000000000',true);
select public.hunt_start_game('77777777-0000-4000-8000-000000000002');
do $$ begin
 begin perform public.hunt_start_game('77777777-0000-4000-8000-000000000003'); raise exception 'FAIL reused code'; exception when others then if sqlerrm not like 'QR marker already used%' then raise; end if; end;
end $$;
reset role;
-- Duplicate within the same event must also fail atomically.
update public.hunt_event_drafts set checkpoints=jsonb_set(checkpoints,'{0,challenges}',jsonb_build_array(jsonb_build_object('type','qr','prompt','Other marker','answer','HL-AABBCCDDEEFF001122334455'),jsonb_build_object('type','qr','prompt','Other marker','answer','HL-AABBCCDDEEFF001122334455'))) where id='77777777-0000-4000-8000-000000000003';
set local role authenticated;
do $$ begin
 begin perform public.hunt_start_game('77777777-0000-4000-8000-000000000003'); raise exception 'FAIL same-event duplicate'; exception when others then if sqlerrm not like 'QR marker already used%' then raise; end if; end;
end $$;
reset role;
update public.hunt_event_drafts set checkpoints=jsonb_set(checkpoints,'{0,challenges}',jsonb_build_array(jsonb_build_object('type','qr','prompt','Other marker','answer','bad-code'))) where id='77777777-0000-4000-8000-000000000003';
set local role authenticated;
do $$ begin
 begin perform public.hunt_start_game('77777777-0000-4000-8000-000000000003'); raise exception 'FAIL malformed marker'; exception when others then if sqlerrm not like '%generated QR marker code%' then raise; end if; end;
end $$;
reset role;
update public.hunt_event_drafts set checkpoints=jsonb_set(checkpoints,'{0,challenges}',jsonb_build_array(jsonb_build_object('type','qr','prompt','Other marker','answer','HL-AABBCCDDEEFF001122334455'))) where id='77777777-0000-4000-8000-000000000003';
set local role authenticated;
select public.hunt_start_game('77777777-0000-4000-8000-000000000003');
select set_config('request.jwt.claim.sub','77777777-7777-4777-8777-000000000001',true);
do $$ declare e uuid:='77777777-0000-4000-8000-000000000002'; v uuid; g jsonb;
begin
 g:=public.hunt_my_game(e); v:=(g->>'visit_id')::uuid;
 if g->'challenge'<>'null'::jsonb or g::text like '%112233445566%' then raise exception 'FAIL pre-arrival leakage'; end if;
 begin perform public.hunt_game_answer(e,v,0,'HL-112233445566778899AABBCC');raise exception 'FAIL no GPS';exception when others then if sqlerrm not like 'All team%' then raise;end if;end;
 g:=public.hunt_game_check_in(e,v,54.6,-5.6,5,clock_timestamp(),'77777777-2222-4222-8222-000000000001');
 if g->'challenge'<>'null'::jsonb then raise exception 'FAIL one person unlock';end if;
 perform set_config('request.jwt.claim.sub','77777777-7777-4777-8777-000000000002',true);
 g:=public.hunt_game_check_in(e,v,54.6,-5.6,5,clock_timestamp(),'77777777-2222-4222-8222-000000000002');
 if g->'challenge'->>'type'<>'qr' or g->'challenge'?'answer' or g::text like '%112233445566%' then raise exception 'FAIL challenge or answer leakage';end if;
 g:=public.hunt_game_answer(e,v,0,'HL-AABBCCDDEEFF001122334455');
 if (g->>'correct')::boolean then raise exception 'FAIL other event code';end if;
 begin perform public.hunt_game_answer(e,v,0,'HL-112233445566778899AABBCC');raise exception 'FAIL no cooldown';exception when others then if sqlerrm not like 'Wait five%' then raise;end if;end;
 begin perform 1 from hunt_private.game_marker_codes;raise exception 'FAIL direct marker access';exception when insufficient_privilege then null;end;
 begin perform 1 from hunt_private.game_marker_claims;raise exception 'FAIL direct evidence access';exception when insufficient_privilege then null;end;
 begin perform public.hunt_team_evidence(e,'77777777-1111-4111-8111-000000000002');raise exception 'FAIL player evidence';exception when insufficient_privilege then null;end;
 perform pg_sleep(5.1);
 g:=public.hunt_game_answer(e,v,0,'hl-1122 3344 5566 7788 99aa bbcc');
 if not (g->>'correct')::boolean then raise exception 'FAIL valid normalized QR';end if;
 g:=public.hunt_my_game(e);
 if not (g->>'finished')::boolean then raise exception 'FAIL marker completion';end if;
 perform set_config('request.jwt.claim.sub','77777777-7777-4777-8777-000000000000',true);
 g:=public.hunt_team_evidence(e,'77777777-1111-4111-8111-000000000002');
 if jsonb_array_length(g->'visits'->0->'markers')<>1 or g->'visits'->0->'markers'->0->>'nickname'<>'Player 2' or g::text like '%112233445566%' then raise exception 'FAIL audit or secret leak';end if;
end $$;
rollback;
