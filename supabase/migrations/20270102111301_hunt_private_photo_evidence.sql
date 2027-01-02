create function hunt_private.advance_visit(p_visit_id uuid) returns void language plpgsql set search_path='' as $$
declare v hunt_private.game_visits; p hunt_private.game_points; next_point int; p_event_id uuid;
begin
 select * into v from hunt_private.game_visits where id=p_visit_id and completed_at is null;
 if not found then raise exception 'This is not a current challenge.'; end if;
 p_event_id:=v.event_id;
 select * into p from hunt_private.game_points where event_id=v.event_id and ordinal=v.point;
 if v.challenge_index+1<jsonb_array_length(p.challenges) then
   update hunt_private.game_visits set challenge_index=challenge_index+1,last_wrong_at=null where id=v.id;
 else
   update hunt_private.game_visits set completed_at=clock_timestamp() where id=v.id;
   select gp.ordinal into next_point from hunt_private.game_points gp where gp.event_id=p_event_id and not exists(select 1 from hunt_private.game_visits old where old.event_id=p_event_id and old.team_id=v.team_id and old.point=gp.ordinal)
   order by ((select count(*) from hunt_private.game_visits av where av.event_id=p_event_id and av.point=gp.ordinal and av.completed_at is null)+1)::numeric/gp.capacity,
   hunt_private.distance_m(p.latitude,p.longitude,gp.latitude,gp.longitude),gp.ordinal limit 1;
   if next_point is null then update hunt_private.game_teams set finished_at=clock_timestamp() where event_id=p_event_id and team_id=v.team_id;
   else insert into hunt_private.game_visits(event_id,team_id,point,step) values(p_event_id,v.team_id,next_point,v.step+1); end if;
 end if;
end; $$;
revoke execute on function hunt_private.advance_visit(uuid) from public,anon,authenticated;

-- Private, bounded practice photos. The bucket is never public. No service key is used by the player.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('huntlocal-practice-photos','huntlocal-practice-photos',false,262144,array['image/jpeg']);
create table hunt_private.game_photos (
 photo_id uuid primary key default gen_random_uuid(),
 event_id uuid not null references hunt_private.games(event_id),
 visit_id uuid not null references hunt_private.game_visits(id),
 challenge_index int not null check(challenge_index between 0 and 19),
 uploader uuid not null references auth.users(id),
 object_name text not null unique,
 reserved_at timestamptz not null default clock_timestamp(),
 expires_at timestamptz not null,
 submitted_at timestamptz,
 byte_size int check(byte_size between 4 and 262144),
 object_etag text,
 unique(visit_id,challenge_index)
);
create index game_photos_event_idx on hunt_private.game_photos(event_id);
create index game_photos_etag_idx on hunt_private.game_photos(event_id,object_etag) where submitted_at is not null and object_etag is not null;
create table hunt_private.game_photo_reviews (
 review_id bigint generated always as identity primary key,
 photo_id uuid not null references hunt_private.game_photos(photo_id),
 decision text not null check(decision in ('approved','rejected','needs_review')),
 reason text not null check(length(trim(reason)) between 3 and 500),
 reviewed_by uuid not null references auth.users(id),
 reviewed_at timestamptz not null default clock_timestamp()
);
create index game_photo_reviews_latest on hunt_private.game_photo_reviews(photo_id,review_id desc);
alter table hunt_private.game_photos enable row level security;
alter table hunt_private.game_photo_reviews enable row level security;
revoke all on hunt_private.game_photos,hunt_private.game_photo_reviews from public,anon,authenticated;
revoke all on sequence hunt_private.game_photo_reviews_review_id_seq from public,anon,authenticated;

-- The same gate is checked at reservation, object insertion, and completion.
create function hunt_private.photo_gate(p_event_id uuid,p_visit_id uuid,p_index integer,p_user uuid)
returns boolean language sql volatile set search_path='' as $$
 select exists(
 select 1 from hunt_private.game_visits v join hunt_private.games g on g.event_id=v.event_id
 join hunt_private.game_points p on p.event_id=v.event_id and p.ordinal=v.point
 join public.hunt_team_members own on own.event_id=v.event_id and own.team_id=v.team_id and own.user_id=p_user
 where v.id=p_visit_id and v.event_id=p_event_id and v.challenge_index=p_index and v.completed_at is null
 and g.closed_at is null and g.paused_at is null and p.challenges->p_index->>'type'='photo'
 and (select count(*) from public.hunt_team_members m where m.event_id=v.event_id and m.team_id=v.team_id)>=2
 and not exists(select 1 from public.hunt_team_members m where m.event_id=v.event_id and m.team_id=v.team_id
  and not exists(select 1 from hunt_private.game_checkins c where c.visit_id=v.id and c.user_id=m.user_id and c.checked_at>=greatest(clock_timestamp()-interval '2 minutes',g.recheck_after)))
 );
$$;
revoke execute on function hunt_private.photo_gate(uuid,uuid,integer,uuid) from public,anon,authenticated;

create function hunt_private.can_upload_photo(p_name text) returns boolean language sql volatile security definer set search_path='' as $$
 select auth.uid() is not null and exists(select 1 from hunt_private.game_photos ph where ph.object_name=p_name and ph.uploader=auth.uid()
 and ph.submitted_at is null and ph.expires_at>=clock_timestamp() and hunt_private.photo_gate(ph.event_id,ph.visit_id,ph.challenge_index,auth.uid()));
$$;
create function hunt_private.can_read_photo(p_name text) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.hunt_admins where user_id=auth.uid()) and exists(select 1 from hunt_private.game_photos where object_name=p_name);
$$;
create function hunt_private.can_remove_photo(p_name text) returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.hunt_admins where user_id=auth.uid()) and exists(select 1 from hunt_private.game_photos ph join hunt_private.games g on g.event_id=ph.event_id where ph.object_name=p_name and g.results_published_at is not null);
$$;
revoke execute on function hunt_private.can_upload_photo(text),hunt_private.can_read_photo(text),hunt_private.can_remove_photo(text) from public,anon;
grant execute on function hunt_private.can_upload_photo(text),hunt_private.can_read_photo(text),hunt_private.can_remove_photo(text) to authenticated;
create policy hunt_photo_upload on storage.objects for insert to authenticated with check(bucket_id='huntlocal-practice-photos' and hunt_private.can_upload_photo(name));
create policy hunt_photo_read on storage.objects for select to authenticated using(bucket_id='huntlocal-practice-photos' and hunt_private.can_read_photo(name));
create policy hunt_photo_remove on storage.objects for delete to authenticated using(bucket_id='huntlocal-practice-photos' and hunt_private.can_remove_photo(name));
-- No UPDATE policy: submitted or staged objects cannot be replaced.

create function hunt_private.begin_photo(p_event_id uuid,p_visit_id uuid,p_index integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); ph hunt_private.game_photos; ident uuid; uploaded boolean;
begin
 perform 1 from hunt_private.games where event_id=p_event_id for update;
 if not hunt_private.photo_gate(p_event_id,p_visit_id,p_index,u) then raise exception 'Photo challenge requires a current visit and fresh GPS check-ins from the whole team.'; end if;
 select * into ph from hunt_private.game_photos where visit_id=p_visit_id and challenge_index=p_index for update;
 if found then
   uploaded:=exists(select 1 from storage.objects o where o.bucket_id='huntlocal-practice-photos' and o.name=ph.object_name);
   if uploaded then return jsonb_build_object('photo_id',ph.photo_id,'uploaded',true); end if;
   if ph.uploader<>u and ph.expires_at>=clock_timestamp() then raise exception 'A teammate is preparing this photo. Wait for them, or try again after two minutes.'; end if;
   update hunt_private.game_photos set uploader=u,expires_at=clock_timestamp()+interval '2 minutes'
    where photo_id=ph.photo_id returning * into ph;
 else
   ident:=gen_random_uuid();
   insert into hunt_private.game_photos(photo_id,event_id,visit_id,challenge_index,uploader,object_name,expires_at)
   values(ident,p_event_id,p_visit_id,p_index,u,p_event_id::text||'/'||ident::text||'.jpg',clock_timestamp()+interval '2 minutes') returning * into ph;
 end if;
 return jsonb_build_object('photo_id',ph.photo_id,'path',ph.object_name,'uploaded',false);
end; $$;

-- The actual file is created only through Storage, never by writing storage.objects metadata.
create function hunt_private.finish_photo(p_event_id uuid,p_visit_id uuid,p_index integer,p_photo_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=hunt_private.require_player(); ph hunt_private.game_photos; obj storage.objects; bytes int; v hunt_private.game_visits;
begin
 perform 1 from hunt_private.games where event_id=p_event_id for update;
 if not hunt_private.photo_gate(p_event_id,p_visit_id,p_index,u) then raise exception 'Photo challenge requires a current visit and fresh GPS check-ins from the whole team.'; end if;
 select * into ph from hunt_private.game_photos where photo_id=p_photo_id and event_id=p_event_id and visit_id=p_visit_id and challenge_index=p_index and submitted_at is null for update;
 if not found then raise exception 'Prepare a photo for your current challenge first.'; end if;
 select * into obj from storage.objects where bucket_id='huntlocal-practice-photos' and name=ph.object_name and owner_id=ph.uploader::text and archived_at is null and not coalesce(is_delete_marker,false);
 if not found then raise exception 'Photo upload is not complete. Retry the submission.'; end if;
 if coalesce(obj.metadata->>'size','')!~'^[0-9]{1,9}$' or lower(coalesce(obj.metadata->>'mimetype',''))<>'image/jpeg' then raise exception 'The uploaded file must be a JPEG photo.'; end if;
 bytes:=(obj.metadata->>'size')::int;
 if bytes not between 4 and 262144 then raise exception 'Photo is too large or empty.'; end if;
 update hunt_private.game_photos set submitted_at=clock_timestamp(),byte_size=bytes,object_etag=nullif(left(coalesce(obj.metadata->>'eTag',obj.metadata->>'etag',''),128),'') where photo_id=ph.photo_id;
 select * into v from hunt_private.game_visits where id=p_visit_id;
 perform hunt_private.advance_visit(v.id);
 return jsonb_build_object('accepted',true,'pending_review',true);
end; $$;

create function hunt_private.review_photo(p_event_id uuid,p_photo_id uuid,p_decision text,p_reason text) returns boolean language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); g hunt_private.games; ph hunt_private.game_photos;
begin
 if not exists(select 1 from public.hunt_admins where user_id=u) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 select * into g from hunt_private.games where event_id=p_event_id for update;
 if not found or g.closed_at is null then raise exception 'End the practice hunt before recording photo review decisions.'; end if;
 if g.results_published_at is not null then raise exception 'Published results are locked.'; end if;
 select * into ph from hunt_private.game_photos where event_id=p_event_id and photo_id=p_photo_id and submitted_at is not null;
 if not found then raise exception 'Submitted photo not found in this event.'; end if;
 if p_decision is null or p_decision not in ('approved','rejected','needs_review') or p_reason is null or length(trim(p_reason)) not between 3 and 500 then raise exception 'Choose a photo decision and enter an audit reason (3–500 characters).'; end if;
 if p_decision='approved' and not exists(select 1 from storage.objects where bucket_id='huntlocal-practice-photos' and name=ph.object_name) then raise exception 'The evidence file is missing; it cannot be approved.'; end if;
 insert into hunt_private.game_photo_reviews(photo_id,decision,reason,reviewed_by) values(ph.photo_id,p_decision,trim(p_reason),u);
 return true;
end; $$;

create function hunt_private.photo_cleanup_list(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from public.hunt_admins where user_id=auth.uid()) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 if not exists(select 1 from hunt_private.games where event_id=p_event_id and results_published_at is not null) then raise exception 'Publish practice results before removing event photos.'; end if;
 return (select coalesce(jsonb_agg(ph.object_name order by ph.object_name),'[]'::jsonb) from hunt_private.game_photos ph join storage.objects o on o.bucket_id='huntlocal-practice-photos' and o.name=ph.object_name where ph.event_id=p_event_id);
end; $$;

create function public.hunt_begin_photo(p_event_id uuid,p_visit_id uuid,p_index integer) returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.begin_photo(p_event_id,p_visit_id,p_index); $$;
create function public.hunt_finish_photo(p_event_id uuid,p_visit_id uuid,p_index integer,p_photo_id uuid) returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.finish_photo(p_event_id,p_visit_id,p_index,p_photo_id); $$;
create function public.hunt_review_photo(p_event_id uuid,p_photo_id uuid,p_decision text,p_reason text) returns boolean language sql security invoker set search_path='' as $$ select hunt_private.review_photo(p_event_id,p_photo_id,p_decision,p_reason); $$;
create function public.hunt_photo_cleanup_list(p_event_id uuid) returns jsonb language sql security invoker set search_path='' as $$ select hunt_private.photo_cleanup_list(p_event_id); $$;
revoke execute on function hunt_private.begin_photo(uuid,uuid,integer),hunt_private.finish_photo(uuid,uuid,integer,uuid),hunt_private.review_photo(uuid,uuid,text,text),hunt_private.photo_cleanup_list(uuid),
 public.hunt_begin_photo(uuid,uuid,integer),public.hunt_finish_photo(uuid,uuid,integer,uuid),public.hunt_review_photo(uuid,uuid,text,text),public.hunt_photo_cleanup_list(uuid) from public,anon;
grant execute on function hunt_private.begin_photo(uuid,uuid,integer),hunt_private.finish_photo(uuid,uuid,integer,uuid),hunt_private.review_photo(uuid,uuid,text,text),hunt_private.photo_cleanup_list(uuid),
 public.hunt_begin_photo(uuid,uuid,integer),public.hunt_finish_photo(uuid,uuid,integer,uuid),public.hunt_review_photo(uuid,uuid,text,text),public.hunt_photo_cleanup_list(uuid) to authenticated;


create or replace function hunt_private.start_game(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare d public.hunt_event_drafts; l public.hunt_practice_lobbies; p jsonb; c jsonb; n int:=0; idx int; photo_count int:=0;
begin
 if not exists(select 1 from public.hunt_admins where user_id=auth.uid()) then raise exception 'Organiser permission required.' using errcode='42501'; end if;
 select * into d from public.hunt_event_drafts where id=p_event_id and state='draft' for update;
 if not found then raise exception 'Event draft not found.'; end if;
 select * into l from public.hunt_practice_lobbies where event_id=p_event_id for update;
 if not found then raise exception 'Open a practice lobby and register teams first.'; end if;
 if exists(select 1 from hunt_private.games where event_id=p_event_id) then raise exception 'This practice hunt has already started.'; end if;
 if l.requires_rules_ack and not exists(select 1 from hunt_private.practice_preflight pr where pr.event_id=p_event_id and pr.source_revision=d.revision) then raise exception 'Confirm the practice safety checklist for the current saved revision first.'; end if;
 if l.requires_rules_ack and exists(select 1 from public.hunt_team_members m join public.hunt_teams t on t.id=m.team_id where t.event_id=p_event_id and t.locked_at is not null and not exists(select 1 from hunt_private.rule_acknowledgements a where a.event_id=m.event_id and a.user_id=m.user_id and a.rules_version=l.rules_version)) then raise exception 'Every locked team member must acknowledge the event rules.'; end if;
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
     if coalesce(c->>'type','') not in ('text','observation','qr','photo') or nullif(btrim(c->>'prompt'),'') is null or (c->>'type'<>'photo' and nullif(btrim(c->>'answer'),'') is null) then raise exception 'Checkpoint % needs a supported challenge and its required instructions or answer.',n; end if;
     if c->>'type'='photo' then photo_count:=photo_count+1; end if;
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
 if photo_count*(select count(*) from hunt_private.game_teams where event_id=p_event_id)>1000 then
   raise exception 'Photo practice is limited to 1,000 possible submissions per event. Reduce photo challenges or participating teams.';
 end if;
 insert into hunt_private.game_visits(event_id,team_id,point,step)
 select p_event_id,t.team_id,s.point,1
 from (select team_id,row_number() over(order by team_id)::int as slot from hunt_private.game_teams where event_id=p_event_id) t
 join hunt_private.initial_slots(p_event_id,(select count(*)::int from hunt_private.game_teams where event_id=p_event_id)) s on s.slot=t.slot;
 return jsonb_build_object('teams',(select count(*) from hunt_private.game_teams where event_id=p_event_id),'checkpoints',n);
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
 if challenge_type='photo' then raise exception 'Submit a photo through the photo evidence flow.'; end if;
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
 perform hunt_private.advance_visit(v.id);
 return jsonb_build_object('correct',true);
end; $$;

create or replace function hunt_private.team_progress(p_event_id uuid)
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
 photo_flags as (
   select v.team_id,count(*) filter(where coalesce(r.decision,'needs_review')<>'approved' or
    (g.results_published_at is null and not exists(select 1 from storage.objects o where o.bucket_id='huntlocal-practice-photos' and o.name=ph.object_name))) as pending
   from hunt_private.game_photos ph join hunt_private.game_visits v on v.id=ph.visit_id cross join game g
   left join lateral (select a.decision from hunt_private.game_photo_reviews a where a.photo_id=ph.photo_id order by a.review_id desc limit 1) r on true
   where ph.event_id=p_event_id and ph.submitted_at is not null group by v.team_id
 ),
 base as (
  select t.team_id,pt.name,coalesce(r.n,0) as members,coalesce(v.n,0) as completed,g.checkpoint_count as total,
    t.finished_at,case when t.finished_at is not null then greatest(0,floor(extract(epoch from t.finished_at-g.started_at)))::bigint end as elapsed_seconds,
    case when g.closed_at is null then v.active_point end as assigned_point,
    case when g.closed_at is null then v.assigned_at end as assigned_at,
    c.last_seen as last_checkin,coalesce(c.fresh,0) as fresh_members,coalesce(c.flags,0) as flagged,coalesce(v.wrongs,0) as wrong_attempts,
    case when rv.decision='excluded' then 'excluded' when coalesce(pf.pending,0)>0 then 'needs_review' else coalesce(rv.decision,case when coalesce(c.flags,0)>0 then 'needs_review' else 'unreviewed' end) end as decision
  from hunt_private.game_teams t join public.hunt_teams pt on pt.id=t.team_id cross join game g
  left join roster r on r.team_id=t.team_id left join visits v on v.team_id=t.team_id left join checks c on c.team_id=t.team_id left join photo_flags pf on pf.team_id=t.team_id
  left join lateral (select a.decision from hunt_private.game_reviews a where a.event_id=t.event_id and a.team_id=t.team_id order by a.review_id desc limit 1) rv on true
  where t.event_id=p_event_id
 ),
 ranked as (
  select b.team_id,rank() over(order by b.finished_at) as rank from base b where b.finished_at is not null and b.decision<>'excluded'
 )
 select b.*,r.rank from base b left join ranked r on r.team_id=b.team_id;
$$;

create or replace function hunt_private.game_control(p_event_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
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
 'submitted_photos',(select count(*) from hunt_private.game_photos ph where ph.event_id=p_event_id and ph.submitted_at is not null),
 'photo_files',(select count(*) from hunt_private.game_photos ph join storage.objects o on o.bucket_id='huntlocal-practice-photos' and o.name=ph.object_name where ph.event_id=p_event_id),
 'teams',coalesce(jsonb_agg(to_jsonb(progress) order by case when decision='excluded' then 2 when finished_at is not null then 0 else 1 end,rank nulls last,completed desc,name,team_id),'[]'::jsonb),
 'points',(select coalesce(jsonb_agg(to_jsonb(points) order by ordinal),'[]'::jsonb) from points))
 into result from progress;
 return result;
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
    from hunt_private.game_marker_claims mc join public.hunt_team_members mm on mm.event_id=v.event_id and mm.team_id=v.team_id and mm.user_id=mc.user_id where mc.visit_id=v.id),
 'photos',(select coalesce(jsonb_agg(jsonb_build_object('photo_id',ph.photo_id,'challenge_index',ph.challenge_index,'nickname',mp.nickname,'submitted_at',ph.submitted_at,'byte_size',ph.byte_size,
   'path',case when exists(select 1 from storage.objects o where o.bucket_id='huntlocal-practice-photos' and o.name=ph.object_name) then ph.object_name end,
   'prompt',p.challenges->ph.challenge_index->>'prompt','instructions',p.challenges->ph.challenge_index->>'instructions',
   'duplicate_indicator',ph.object_etag is not null and exists(select 1 from hunt_private.game_photos other where other.event_id=ph.event_id and other.photo_id<>ph.photo_id and other.submitted_at is not null and other.object_etag=ph.object_etag),
   'decision',coalesce((select a.decision from hunt_private.game_photo_reviews a where a.photo_id=ph.photo_id order by a.review_id desc limit 1),'needs_review'),
   'reviews',(select coalesce(jsonb_agg(jsonb_build_object('decision',a.decision,'reason',a.reason,'reviewed_at',a.reviewed_at) order by a.review_id desc),'[]'::jsonb) from hunt_private.game_photo_reviews a where a.photo_id=ph.photo_id)
  ) order by ph.challenge_index),'[]'::jsonb) from hunt_private.game_photos ph join public.hunt_team_members mp on mp.event_id=v.event_id and mp.team_id=v.team_id and mp.user_id=ph.uploader where ph.visit_id=v.id and ph.submitted_at is not null)) order by v.step),'[]'::jsonb)
  from hunt_private.game_visits v join hunt_private.game_points p on p.event_id=v.event_id and p.ordinal=v.point where v.event_id=p_event_id and v.team_id=p_team_id),
 'rules_acknowledgements',(select coalesce(jsonb_agg(jsonb_build_object('nickname',m.nickname,'acknowledged_at',a.acknowledged_at) order by a.acknowledged_at),'[]'::jsonb) from public.hunt_team_members m join public.hunt_practice_lobbies l on l.event_id=m.event_id join hunt_private.rule_acknowledgements a on a.event_id=m.event_id and a.user_id=m.user_id and a.rules_version=l.rules_version where m.team_id=p_team_id and m.event_id=p_event_id),
 'reviews',(select coalesce(jsonb_agg(jsonb_build_object('decision',a.decision,'reason',a.reason,'reviewed_at',a.reviewed_at) order by a.review_id desc),'[]'::jsonb) from hunt_private.game_reviews a where a.event_id=p_event_id and a.team_id=p_team_id))
 into result from public.hunt_teams t where t.id=p_team_id and t.event_id=p_event_id;
 return result;
end; $$;

create or replace function hunt_private.standard_practice_rules() returns text language sql immutable set search_path='' as $rules$
 select $text$This is a free practice hunt. No cash prizes or entry fees.
Stay together as a team and walk between checkpoints. Stop safely before using your phone. Follow road rules, respect other people and never enter unsafe or restricted areas.
Use your own signed-in phone. Every team member must check in personally. Do not fake GPS readings, share marker codes or answers with other teams, or interfere with checkpoints.
If the hunt pauses, ends, your connection is lost, or a location is unsafe, stop travelling and follow organiser instructions. Safety comes before finish times. You may stop participating at any time.
Finish times and checkpoint evidence are recorded by the server. Standings are provisional until the organiser reviews and publishes practice results. GPS readings, marker verification and suspicious activity flags are not conclusive proof of cheating.
Photo challenges are optional for event organisers. If your event uses one, photograph only the requested object or landmark. Do not photograph people, number plates or private information. Submitted photos and the submitting nickname/time are available to the organiser for practice review; the image is not shared with other teams.$text$::text;
$rules$;
