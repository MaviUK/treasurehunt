begin;
insert into auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at)
select ('66666666-6666-4666-8666-'||lpad(i::text,12,'0'))::uuid,'authenticated','authenticated','rules-test-'||i||'@example.invalid',now(),now(),now() from generate_series(0,2) i;
insert into public.hunt_admins(user_id) values('66666666-6666-4666-8666-000000000000');
insert into public.hunt_series(id,title,town,recurrence,first_date,start_time,created_by)
values('66666666-0000-4000-8000-000000000001','Synthetic rules test','Test town','once','2027-01-02','12:00','66666666-6666-4666-8666-000000000000');
insert into public.hunt_event_drafts(id,series_id,title,town,event_date,start_time,created_by,min_players,max_players,additional_rules,checkpoints)
values('66666666-0000-4000-8000-000000000002','66666666-0000-4000-8000-000000000001','Synthetic rules test','Test town','2027-01-02','12:00','66666666-6666-4666-8666-000000000000',2,2,'Meet the practice organiser before beginning.',
jsonb_build_array(jsonb_build_object('name','Point A','clue','Private clue','latitude',54.6,'longitude',-5.6,'radius',40,'capacity',10,'challenges',jsonb_build_array(jsonb_build_object('type','text','prompt','Colour?','answer','green')))));
set local role authenticated;
do $$ declare e uuid:='66666666-0000-4000-8000-000000000002'; a uuid:='66666666-6666-4666-8666-000000000000'; p1 uuid:='66666666-6666-4666-8666-000000000001';p2 uuid:='66666666-6666-4666-8666-000000000002';
 l jsonb; version text; team uuid; code text; rev int; original_rev int; s jsonb;
begin
 perform set_config('request.jwt.claim.sub',a::text,true);
 l:=public.hunt_set_practice_lobby(e,true);version:=l->>'rules_version';
 if not (l->>'requires_rules_ack')::boolean or length(version)<>64 or l->>'rules_text' not like '%Meet the practice organiser%' or l->>'rules_text' like '%Private clue%' then raise exception 'FAIL rules snapshot';end if;
 begin update public.hunt_event_drafts set additional_rules='Changed' where id=e;raise exception 'FAIL changed rules';exception when others then if sqlerrm not like 'Practice rules are frozen%' then raise;end if;end;
 perform public.hunt_set_practice_lobby(e,false);l:=public.hunt_set_practice_lobby(e,true);
 if l->>'rules_version'<>version then raise exception 'FAIL reopening changed rules';end if;
 perform set_config('request.jwt.claim.sub',p1::text,true);
 begin perform public.hunt_create_team(e,'Rules team','Captain');raise exception 'FAIL no acknowledgement';exception when others then if sqlerrm not like 'Read and acknowledge%' then raise;end if;end;
 begin perform public.hunt_acknowledge_rules(e,repeat('0',64));raise exception 'FAIL incorrect version';exception when others then if sqlerrm not like 'Event rules changed%' then raise;end if;end;
 perform public.hunt_acknowledge_rules(e,version);
 perform public.hunt_acknowledge_rules(e,version); -- idempotent
 team:=public.hunt_create_team(e,'Rules team','Captain');
 code:=public.hunt_my_teams()->0->>'invite_code';
 begin perform public.hunt_confirm_preflight(e,1,true,true,true);raise exception 'FAIL player preflight';exception when insufficient_privilege then null;end;
 begin perform 1 from hunt_private.rule_acknowledgements;raise exception 'FAIL direct acknowledgements';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub',p2::text,true);
 begin perform public.hunt_join_team(e,code,'Mate');raise exception 'FAIL captain acknowledged for member';exception when others then if sqlerrm not like 'Read and acknowledge%' then raise;end if;end;
 perform public.hunt_acknowledge_rules(e,version);
 perform public.hunt_join_team(e,code,'Mate');
 perform set_config('request.jwt.claim.sub',p1::text,true);
 perform public.hunt_lock_team(e);
 perform set_config('request.jwt.claim.sub',a::text,true);
 s:=public.hunt_practice_summary(e);
 if (s->'teams'->0->>'acknowledged')::int<>2 then raise exception 'FAIL roster ack counts';end if;
 begin perform public.hunt_start_game(e);raise exception 'FAIL start without preflight';exception when others then if sqlerrm not like 'Confirm the practice safety%' then raise;end if;end;
 select revision into original_rev from public.hunt_event_drafts where id=e;
 begin perform public.hunt_confirm_preflight(e,original_rev,true,false,true);raise exception 'FAIL incomplete checklist';exception when others then if sqlerrm not like 'Confirm all practice safety%' then raise;end if;end;
 perform public.hunt_confirm_preflight(e,original_rev,true,true,true);
 update public.hunt_event_drafts set checkpoints=jsonb_set(checkpoints,'{0,clue}',to_jsonb('Updated private clue'::text)) where id=e;
 select revision into rev from public.hunt_event_drafts where id=e;
 if rev=original_rev then raise exception 'FAIL no revision change';end if;
 begin perform public.hunt_start_game(e);raise exception 'FAIL stale checklist';exception when others then if sqlerrm not like 'Confirm the practice safety%' then raise;end if;end;
 begin perform public.hunt_confirm_preflight(e,original_rev,true,true,true);raise exception 'FAIL preflight stale revision';exception when others then if sqlerrm not like 'Save and reload%' then raise;end if;end;
 perform public.hunt_confirm_preflight(e,rev,true,true,true);
 perform public.hunt_start_game(e);
 s:=public.hunt_practice_summary(e);
 if (s->'preflight'->>'revision')::int<>rev then raise exception 'FAIL preflight stored';end if;
 s:=public.hunt_team_evidence(e,team);
 if jsonb_array_length(s->'rules_acknowledgements')<>2 then raise exception 'FAIL acknowledgement evidence';end if;
 begin perform public.hunt_confirm_preflight(e,rev,true,true,true);raise exception 'FAIL changed preflight after game';exception when others then if sqlerrm not like 'This practice hunt has already started%' then raise;end if;end;
end $$;
select 'PASS: immutable public rules, individual acknowledgement, private audit, organiser-only preflight, revision-bound safety checklist, successful start' as result;
rollback;
