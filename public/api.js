import {SUPABASE_URL,PUBLISHABLE_KEY} from './config.js';
let token=null;
let currentUser=null,refreshToken=null,expiresAt=0,renewing=null;
function acceptSession(d){token=d.access_token;refreshToken=d.refresh_token;expiresAt=Date.now()+1000*(d.expires_in||3600);currentUser=d.user||currentUser;}
async function renewSession(){
 if(!refreshToken||!token||Date.now()<expiresAt-60000)return;
 if(!renewing)renewing=request('/auth/v1/token?grant_type=refresh_token',{method:'POST',auth:false,body:{refresh_token:refreshToken}}).then(acceptSession).finally(()=>{renewing=null});
 await renewing;
}
async function request(path,{method='GET',body,auth=true,prefer}={}){
  const headers={apikey:PUBLISHABLE_KEY,'Content-Type':'application/json'};
  if(auth){await renewSession();if(!token)throw Error('Sign in first.');headers.Authorization='Bearer '+token}
  if(prefer)headers.Prefer=prefer;
  const controller=new AbortController(),timeout=setTimeout(()=>controller.abort(),12000);
  try{
    const response=await fetch(SUPABASE_URL+path,{method,headers,body:body===undefined?undefined:JSON.stringify(body),signal:controller.signal,cache:'no-store'});
    let data;try{data=await response.json()}catch(e){if(e.name==='AbortError')throw e;data=null}
    if(!response.ok)throw Error(data?.msg||data?.message||data?.error_description||(response.status===401?'Session expired. Sign in again.':'Request failed ('+response.status+').'));
    return data;
  }catch(e){if(e.name==='AbortError')throw Error('Connection timed out. Refresh your status before retrying.');throw e}
  finally{clearTimeout(timeout)}
}
export async function signIn(email,password){
  const d=await request('/auth/v1/token?grant_type=password',{method:'POST',auth:false,body:{email,password}});
  acceptSession(d);
  try {
    const membership=await request('/rest/v1/hunt_admins?select=user_id');
    if(!membership?.length)throw Error('Your account is signed in but has not been granted organiser access.');
  } catch(e){token=null;currentUser=null;refreshToken=null;expiresAt=0;throw e}
  return currentUser;
}
export async function signUp(email,password){
  return request('/auth/v1/signup',{method:'POST',auth:false,body:{email,password}});
}
export async function signOut(){try{if(token)await request('/auth/v1/logout',{method:'POST'})}finally{token=null;currentUser=null;refreshToken=null;expiresAt=0}}
export async function readEvents(){
  const [series,events]=await Promise.all([request('/rest/v1/hunt_series?select=*&order=created_at.desc'),request('/rest/v1/hunt_event_drafts?select=*&order=event_date.asc,start_time.asc')]);
  return {series,events};
}
export async function createSeries(form){
  return request('/rest/v1/rpc/hunt_create_series',{method:'POST',body:form});
}
export async function saveEvent(d){
  const fields=['title','town','event_date','start_time','max_teams','min_players','max_players','prize_pence','checkpoints','state','additional_rules','registration_cutoff_minutes'];
  const patch=Object.fromEntries(fields.map(f=>[f,d[f]]));
  const rows=await request('/rest/v1/hunt_event_drafts?id=eq.'+encodeURIComponent(d.id)+'&revision=eq.'+Number(d.revision),{method:'PATCH',body:patch,prefer:'return=representation'});
  if(!rows?.length)throw Error('This draft changed on another device. Reload before saving again.');
  return rows[0];
}

// Practice-player access uses confirmed Supabase Auth users, not organiser membership.
export async function signInPlayer(email,password){
  const d=await request('/auth/v1/token?grant_type=password',{method:'POST',auth:false,body:{email,password}});
  acceptSession(d);return currentUser;
}
export const readPracticeLobbies=()=>rpc('hunt_player_lobbies');
const rpc=(name,params={})=>request('/rest/v1/rpc/'+name,{method:'POST',body:params});
export const readMyTeams=()=>rpc('hunt_my_teams');
export const createPracticeTeam=(eventId,name,nickname)=>rpc('hunt_create_team',{p_event_id:eventId,p_name:name,p_nickname:nickname});
export const joinPracticeTeam=(eventId,code,nickname)=>rpc('hunt_join_team',{p_event_id:eventId,p_code:code,p_nickname:nickname});
export const lockPracticeTeam=eventId=>rpc('hunt_lock_team',{p_event_id:eventId});
export const leavePracticeTeam=eventId=>rpc('hunt_leave_team',{p_event_id:eventId});
export async function readPracticeSummary(eventId){
 const [practice,game]=await Promise.all([rpc('hunt_practice_summary',{p_event_id:eventId}),rpc('hunt_game_summary',{p_event_id:eventId})]);
 return practice?{...practice,game}:null;
}
export const setPracticeLobby=(eventId,open)=>rpc('hunt_set_practice_lobby',{p_event_id:eventId,p_open:open});

export const readMyGame=eventId=>rpc('hunt_my_game',{p_event_id:eventId});
export const startPracticeGame=eventId=>rpc('hunt_start_game',{p_event_id:eventId});
export const gameCheckIn=(eventId,visitId,position,deviceId)=>rpc('hunt_game_check_in',{
 p_event_id:eventId,p_visit_id:visitId,p_lat:position.coords.latitude,p_lon:position.coords.longitude,
 p_accuracy:position.coords.accuracy,p_sample_at:new Date(position.timestamp).toISOString(),p_device:deviceId
});
export const gameAnswer=(eventId,visitId,index,answer)=>rpc('hunt_game_answer',{p_event_id:eventId,p_visit_id:visitId,p_index:index,p_answer:answer});

export const pausePracticeGame=(eventId,pause)=>rpc('hunt_pause_game',{p_event_id:eventId,p_pause:pause});

export async function searchCheckpointAddress(query,town){
  await renewSession();
  if(!token)throw Error('Sign in as an organiser first.');
  const res=await fetch('/api/checkpoint-search',{method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+token},body:JSON.stringify({query,town})});
  let data;
  try{data=await res.json()}catch{data=null}
  if(!res.ok)throw Error(data?.error||(res.status===429?'Too many searches. Wait a minute and try again.':'Address search is unavailable. Use the map or try again.'));
  return data.results||[];
}

export const readLeaderboard=eventId=>rpc('hunt_leaderboard',{p_event_id:eventId});
export const readGameControl=eventId=>rpc('hunt_game_control',{p_event_id:eventId});
export const readTeamEvidence=(eventId,teamId)=>rpc('hunt_team_evidence',{p_event_id:eventId,p_team_id:teamId});
export const closePracticeGame=eventId=>rpc('hunt_close_game',{p_event_id:eventId});
export const reviewPracticeTeam=(eventId,teamId,decision,reason)=>rpc('hunt_review_team',{p_event_id:eventId,p_team_id:teamId,p_decision:decision,p_reason:reason});
export const publishPracticeResults=eventId=>rpc('hunt_publish_results',{p_event_id:eventId});

export const acknowledgePracticeRules=(eventId,version)=>rpc('hunt_acknowledge_rules',{p_event_id:eventId,p_rules_version:version});
export const confirmPracticePreflight=(eventId,revision,checks)=>rpc('hunt_confirm_preflight',{p_event_id:eventId,p_revision:revision,p_safe_route:checks.safe_route,p_markers:checks.markers,p_briefed:checks.briefed});

export const beginPhoto=(eventId,visitId,index)=>rpc('hunt_begin_photo',{p_event_id:eventId,p_visit_id:visitId,p_index:index});
export const finishPhoto=(eventId,visitId,index,photoId)=>rpc('hunt_finish_photo',{p_event_id:eventId,p_visit_id:visitId,p_index:index,p_photo_id:photoId});
export const reviewPhoto=(eventId,photoId,decision,reason)=>rpc('hunt_review_photo',{p_event_id:eventId,p_photo_id:photoId,p_decision:decision,p_reason:reason});
export const photoCleanupList=eventId=>rpc('hunt_photo_cleanup_list',{p_event_id:eventId});
const PHOTO_BUCKET='huntlocal-practice-photos';
function storagePath(path){
 if(!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$/.test(path))throw Error('Invalid evidence path.');
 return path.split('/').map(encodeURIComponent).join('/');
}
async function storageRequest(path,{method='GET',body,headers={},kind='json'}={}){
 await renewSession();if(!token)throw Error('Sign in first.');
 const controller=new AbortController(),timeout=setTimeout(()=>controller.abort(),30000);
 try{
   const response=await fetch(SUPABASE_URL+'/storage/v1/object/'+path,{method,body,headers:{...headers,apikey:PUBLISHABLE_KEY,Authorization:'Bearer '+token},signal:controller.signal,cache:'no-store'});
   if(!response.ok)throw Error('Private evidence storage request failed ('+response.status+'). Check your connection and current hunt status.');
   return kind==='blob'?await response.blob():await response.json();
 }catch(e){if(e.name==='AbortError')throw Error('Photo transfer timed out. Refresh or retry the previous upload before taking another photo.');throw e}
 finally{clearTimeout(timeout)}
}
export const uploadPhoto=(path,blob)=>storageRequest(PHOTO_BUCKET+'/'+storagePath(path),{method:'POST',body:blob,headers:{'Content-Type':'image/jpeg','x-upsert':'false','Cache-Control':'no-store'}});
export const readPhoto=path=>storageRequest('authenticated/'+PHOTO_BUCKET+'/'+storagePath(path),{kind:'blob'});
export const removePhotos=paths=>storageRequest(PHOTO_BUCKET,{method:'DELETE',body:JSON.stringify({prefixes:paths.map(path=>{storagePath(path);return path})}),headers:{'Content-Type':'application/json'}});

export const postAnnouncement=(eventId,kind,message)=>rpc('hunt_post_announcement',{p_event_id:eventId,p_kind:kind,p_message:message});
export const ackAnnouncement=(eventId,announcementId)=>rpc('hunt_ack_announcement',{p_event_id:eventId,p_announcement_id:announcementId});
