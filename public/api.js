import {SUPABASE_URL,PUBLISHABLE_KEY} from './config.js';
let token=null;
let currentUser=null;
async function request(path,{method='GET',body,auth=true,prefer}={}){
  const headers={apikey:PUBLISHABLE_KEY,'Content-Type':'application/json'};
  if(auth){if(!token)throw Error('Sign in first.');headers.Authorization='Bearer '+token}
  if(prefer)headers.Prefer=prefer;
  const response=await fetch(SUPABASE_URL+path,{method,headers,body:body===undefined?undefined:JSON.stringify(body)});
  let data;try{data=await response.json()}catch{data=null}
  if(!response.ok)throw Error(data?.msg||data?.message||data?.error_description||(response.status===401?'Session expired. Sign in again.':'Request failed ('+response.status+').'));
  return data;
}
export async function signIn(email,password){
  const d=await request('/auth/v1/token?grant_type=password',{method:'POST',auth:false,body:{email,password}});
  token=d.access_token;currentUser=d.user;
  try {
    const membership=await request('/rest/v1/hunt_admins?select=user_id');
    if(!membership?.length)throw Error('Your account is signed in but has not been granted organiser access.');
  } catch(e){token=null;currentUser=null;throw e}
  return currentUser;
}
export async function signUp(email,password){
  return request('/auth/v1/signup',{method:'POST',auth:false,body:{email,password}});
}
export async function signOut(){try{if(token)await request('/auth/v1/logout',{method:'POST'})}finally{token=null;currentUser=null}}
export async function readEvents(){
  const [series,events]=await Promise.all([request('/rest/v1/hunt_series?select=*&order=created_at.desc'),request('/rest/v1/hunt_event_drafts?select=*&order=event_date.asc,start_time.asc')]);
  return {series,events};
}
export async function createSeries(form){
  return request('/rest/v1/rpc/hunt_create_series',{method:'POST',body:form});
}
export async function saveEvent(d){
  const fields=['title','town','event_date','start_time','max_teams','min_players','max_players','prize_pence','checkpoints','state'];
  const patch=Object.fromEntries(fields.map(f=>[f,d[f]]));
  const rows=await request('/rest/v1/hunt_event_drafts?id=eq.'+encodeURIComponent(d.id)+'&revision=eq.'+Number(d.revision),{method:'PATCH',body:patch,prefer:'return=representation'});
  if(!rows?.length)throw Error('This draft changed on another device. Reload before saving again.');
  return rows[0];
}
