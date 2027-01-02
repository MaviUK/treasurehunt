begin;
-- No real image is uploaded. Test reservation, authorization, missing-file gates,
-- then exercise review with rollback-only synthetic submitted evidence.
insert into auth.users(id,aud,role,email,email_confirmed_at,created_at,updated_at)
select ('33333333-3333-4333-8333-'||lpad(i::text,12,'0'))::uuid,'authenticated','authenticated','photo-test-'||i||'@example.invalid',now(),now(),now() from generate_series(0,2) i;
insert into public.hunt_admins(user_id) values('33333333-3333-4333-8333-000000000000');
insert into public.hunt_series(id,title,town,recurrence,first_date,start_time,created_by)
values('33333333-0000-4000-8000-000000000001','Synthetic photo test','Test town','once','2027-01-02','12:00','33333333-3333-4333-8333-000000000000');
insert into public.hunt_event_drafts(id,series_id,title,town,event_date,start_time,created_by,min_players,max_players,checkpoints)
values('33333333-0000-4000-8000-000000000002','33333333-0000-4000-8000-000000000001','Synthetic photo test','Test town','2027-01-02','12:00','33333333-3333-4333-8333-000000000000',2,2,
jsonb_build_array(jsonb_build_object('name','Point A','clue','Synthetic clue','latitude',54.6,'longitude',-5.6,'radius',40,'capacity',10,'challenges',jsonb_build_array(jsonb_build_object('type','photo','prompt','Photo the example object','answer','','instructions','Object only')))));
insert into public.hunt_practice_lobbies(event_id,title,town,event_date,start_time,max_teams,min_players,max_players,state,source_revision)
values('33333333-0000-4000-8000-000000000002','Synthetic photo test','Test town','2027-01-02','12:00',100,2,2,'registration',1);
insert into public.hunt_teams(id,event_id,name,captain_id,invite_code,locked_at)
values('33333333-1111-4111-8111-000000000002','33333333-0000-4000-8000-000000000002','Test team','33333333-3333-4333-8333-000000000001','FFCCCCBBBB111111',now());
insert into public.hunt_team_members(event_id,user_id,team_id,nickname)
select '33333333-0000-4000-8000-000000000002',('33333333-3333-4333-8333-'||lpad(i::text,12,'0'))::uuid,'33333333-1111-4111-8111-000000000002','Player '||i from generate_series(1,2) i;
set local role authenticated;
do $$ declare e uuid:='33333333-0000-4000-8000-000000000002';a uuid:='33333333-3333-4333-8333-000000000000';p1 uuid:='33333333-3333-4333-8333-000000000001';p2 uuid:='33333333-3333-4333-8333-000000000002';v uuid;g jsonb;ph jsonb;pid uuid;path text;
begin
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform public.hunt_start_game(e);
 perform set_config('request.jwt.claim.sub',p1::text,true);
 g:=public.hunt_my_game(e);v:=(g->>'visit_id')::uuid;
 if g->'challenge'<>'null'::jsonb then raise exception 'FAIL pre-GPS prompt';end if;
 begin perform public.hunt_begin_photo(e,v,0);raise exception 'FAIL no GPS';exception when others then if sqlerrm not like 'Photo challenge requires%' then raise;end if;end;
 perform public.hunt_game_check_in(e,v,54.6,-5.6,5,clock_timestamp(),'33333333-2222-4222-8222-000000000001');
 begin perform public.hunt_begin_photo(e,v,0);raise exception 'FAIL half roster';exception when others then if sqlerrm not like 'Photo challenge requires%' then raise;end if;end;
 perform set_config('request.jwt.claim.sub',p2::text,true);
 g:=public.hunt_game_check_in(e,v,54.6,-5.6,5,clock_timestamp(),'33333333-2222-4222-8222-000000000002');
 if g->'challenge'->>'type'<>'photo' or g->'challenge'?'answer' then raise exception 'FAIL photo prompt';end if;
 begin perform public.hunt_game_answer(e,v,0,'bypass');raise exception 'FAIL text bypass';exception when others then if sqlerrm not like 'Submit a photo%' then raise;end if;end;
 ph:=public.hunt_begin_photo(e,v,0);pid:=(ph->>'photo_id')::uuid;path:=ph->>'path';
 if ph->>'uploaded'<>'false' or not hunt_private.can_upload_photo(path) or hunt_private.can_upload_photo(path||'no') or hunt_private.can_read_photo(path) or hunt_private.can_remove_photo(path) then raise exception 'FAIL path authorization';end if;
 begin perform public.hunt_finish_photo(e,v,0,pid);raise exception 'FAIL missing object';exception when others then if sqlerrm not like 'Photo upload is not complete%' then raise;end if;end;
 begin perform 1 from hunt_private.game_photos;raise exception 'FAIL direct private photos';exception when insufficient_privilege then null;end;
 begin perform public.hunt_review_photo(e,pid,'approved','Test');raise exception 'FAIL player review';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub',p1::text,true);
 if hunt_private.can_upload_photo(path) or hunt_private.can_read_photo(path) then raise exception 'FAIL teammate accesses file';end if;
 begin perform public.hunt_begin_photo(e,v,0);raise exception 'FAIL competing upload';exception when others then if sqlerrm not like 'A teammate is preparing%' then raise;end if;end;
 perform set_config('request.jwt.claim.sub',a::text,true);
 if not hunt_private.can_read_photo(path) or hunt_private.can_remove_photo(path) then raise exception 'FAIL organiser access';end if;
 perform public.hunt_pause_game(e,true);
 perform set_config('request.jwt.claim.sub',p2::text,true);
 if hunt_private.can_upload_photo(path) then raise exception 'FAIL pause storage gate';end if;
 perform set_config('request.jwt.claim.sub',a::text,true);perform public.hunt_pause_game(e,false);
 perform set_config('request.jwt.claim.sub',p2::text,true);
 if hunt_private.can_upload_photo(path) then raise exception 'FAIL resume stale GPS storage gate';end if;
end $$;
reset role;
-- Synthetic post-upload state only, to test the complete review pipeline; do not create made-up Storage metadata.
update hunt_private.game_photos set submitted_at=clock_timestamp(),byte_size=100,object_etag='synthetic-only' where event_id='33333333-0000-4000-8000-000000000002';
select hunt_private.advance_visit(visit_id) from hunt_private.game_photos where event_id='33333333-0000-4000-8000-000000000002';
set local role authenticated;
do $$ declare e uuid:='33333333-0000-4000-8000-000000000002';tid uuid:='33333333-1111-4111-8111-000000000002'; a uuid:='33333333-3333-4333-8333-000000000000';g jsonb;pid uuid;
begin
 perform set_config('request.jwt.claim.sub',a::text,true);
 g:=public.hunt_game_control(e);
 if (g->>'pending_finishers')::int<>1 or (g->>'submitted_photos')::int<>1 then raise exception 'FAIL photo flags';end if;
 g:=public.hunt_team_evidence(e,tid);pid:=(g->'visits'->0->'photos'->0->>'photo_id')::uuid;
 if g->'visits'->0->'photos'->0->>'decision'<>'needs_review' or g->'visits'->0->'photos'->0->>'path' is not null then raise exception 'FAIL evidence missing-file display';end if;
 begin perform public.hunt_review_photo(e,pid,'rejected','Test');raise exception 'FAIL review during hunt';exception when others then if sqlerrm not like 'End the practice hunt%' then raise;end if;end;
 perform public.hunt_close_game(e);
 perform public.hunt_review_team(e,tid,'cleared','Travel reviewed');
 begin perform public.hunt_publish_results(e);raise exception 'FAIL clear bypass photo';exception when others then if sqlerrm not like 'Review all%' then raise;end if;end;
 begin perform public.hunt_review_photo(e,pid,'approved','Test');raise exception 'FAIL approving missing file';exception when others then if sqlerrm not like 'The evidence file is missing%' then raise;end if;end;
 perform public.hunt_review_photo(e,pid,'rejected','Missing evidence file');
 begin perform public.hunt_publish_results(e);raise exception 'FAIL rejected photo without excluding team';exception when others then if sqlerrm not like 'Review all%' then raise;end if;end;
 perform public.hunt_review_team(e,tid,'excluded','Photo not approved');
 perform public.hunt_publish_results(e);
 begin perform public.hunt_review_photo(e,pid,'approved','Late edit');raise exception 'FAIL locked photo review';exception when others then if sqlerrm not like 'Published results are locked%' then raise;end if;end;
 if public.hunt_photo_cleanup_list(e)<>'[]'::jsonb then raise exception 'FAIL cleanup list should be empty';end if;
 perform set_config('request.jwt.claim.sub','33333333-3333-4333-8333-000000000001',true);
 begin perform public.hunt_photo_cleanup_list(e);raise exception 'FAIL player cleanup';exception when insufficient_privilege then null;end;
end $$;
select 'PASS: photo GPS/visit gate, private path permission, missing-object rejection, pause, photo review and publication lock. Real storage upload still requires field testing.' as result;
rollback;
