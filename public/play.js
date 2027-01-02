import * as api from './api.js';
import {scheduleDetails,playerAnnouncements} from './event-operations.js';
import {preparePhoto,photoPlayerForm} from './photo-evidence.js';
import {rulesDetails,rulesAcknowledgement} from './practice-rules.js';
import {normalizeMarkerCode} from './marker-code.js';
import {openMarkerScanner} from './marker-scan.js';
import {playerStandings} from './control.js';
import {stateIsFresh} from './connection.js';
const app=document.querySelector('#player-app');
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const fmt=d=>new Date(d+'T12:00:00Z').toLocaleDateString('en-GB',{weekday:'short',day:'numeric',month:'short',year:'numeric',timeZone:'Europe/London'});
let user=null,lobbies=[],teams=[],notice='',error=false,busy=false,selection=null,actionMode='create',timer=null;
const boards=new Map(),photoDrafts=new Map(),photoPreparing=new Set();
const photoKey=(event,visit,index)=>[event,visit,index].join(':');
function releasePhoto(key){const draft=photoDrafts.get(key);if(draft)URL.revokeObjectURL(draft.url);photoDrafts.delete(key)}
function sameVisit(event,visit,index){return !!(user&&teams.some(t=>t.event_id===event&&t.game?.visit_id===visit&&t.game?.index===Number(index)&&!t.game.closed&&!t.game.paused&&!t.game.finished))}
function currentPhoto(event,visit,index){return fresh()&&sameVisit(event,visit,index)&&teams.some(t=>t.event_id===event&&t.game.challenge?.type==='photo')}
function prunePhotos(){for(const key of photoDrafts.keys()){if(!sameVisit(...key.split(':')))releasePhoto(key)}}
let lastSync=0,refreshGeneration=0,renderedFresh=false;
const fresh=()=>stateIsFresh(lastSync,navigator.onLine);
function banner(){return notice?'<div role="status" class="notice '+(error?'err':'')+'">'+esc(notice)+'</div>':''}
async function refresh(){
 const generation=++refreshGeneration;
 const [l,t]=await Promise.all([api.readPracticeLobbies(),api.readMyTeams()]);
 const updated=await Promise.all((t||[]).map(async team=>({...team,game:team.locked?await api.readMyGame(team.event_id):null})));
 if(generation!==refreshGeneration)return;
 lobbies=l||[];teams=updated;lastSync=Date.now();prunePhotos();
 await Promise.all([...boards.entries()].map(async([id,entry])=>{
   if(!teams.some(team=>team.event_id===id&&team.game)){boards.delete(id);return}
   if(Date.now()-entry.checked<15000)return;
   try{const data=await api.readLeaderboard(id);if(boards.has(id))boards.set(id,{data,checked:Date.now()})}catch{entry.checked=Date.now()}
 }));
}
function login(){return '<div class="auth-grid"><section class="hero"><div class="eyebrow">HuntLocal · Practice</div><h1>Find your <em>team.</em></h1><p>Every person signs in on their own phone. Create a team, share its invite code, then lock your roster when everyone has joined.</p><div class="actions"><a class="btn secondary" href="demo.html">Try the clue walkthrough</a></div></section><section class="card"><h2>Player account</h2><p class="muted">Sign in with your verified email, or create a new account.</p>'+banner()+'<form id="login-form" class="form"><label class="field">Email<input type="email" name="email" required autocomplete="username"></label><label class="field">Password<input type="password" name="password" required minlength="8" autocomplete="current-password"></label><button class="btn primary">Sign in</button><button type="submit" name="signup" value="true" class="btn secondary">Create account</button></form><p class="small muted">Practice registration is free. Use a nickname, not your full name. Team names and progress are visible to other participants in the same event. Practice only: GPS is requested when you press Check in. We retain attendance time, distance and accuracy, not your submitted coordinates. Optional photo evidence is retained privately for organiser review. No cash prizes.</p></section></div>'}
function teamCard(t){
  const n=t.members.length,ready=n>=t.min_players,open=t.registration_state==='registration';
  return '<article class="card teamcard"><div class="edit-head"><div><span class="eyebrow">'+esc(t.town)+' · '+esc(fmt(t.event_date))+'</span><h2>'+esc(t.name)+'</h2><p class="small muted">'+esc(t.title)+'</p></div><span class="tag '+(t.locked?'':'warn')+'">'+(t.locked?'Roster locked':'Forming team')+'</span></div><div class="countline"><strong>'+n+' / '+t.max_players+'</strong><span>players · minimum '+t.min_players+'</span></div><div class="progress light"><div style="width:'+100*n/t.max_players+'%"></div></div>'+t.members.map((m,i)=>'<div class="team-row"><div class="avatar">'+esc(m.nickname.slice(0,1).toUpperCase())+'</div><div class="label"><b>'+esc(m.nickname)+'</b><div class="small muted">'+(m.is_captain?'Captain':'Player')+(m.is_self?' · You':'')+'</div></div><span class="tag">Joined</span></div>').join('')+(t.invite_code?'<div class="invite"><span class="eyebrow">Team invite code</span><strong>'+esc(t.invite_code)+'</strong><p class="small muted">Share this code privately with your teammates. They must sign in and select the same event.</p><button class="btn secondary small-btn" data-action="copy" data-id="'+t.id+'">Copy code</button></div>':'')+'<p class="small muted">'+(t.locked?(t.game?'Roster locked.':'Roster locked. Wait for the organiser to start the practice hunt; refresh for status.'):!open?'Registration is closed. This roster was not locked in time and cannot enter the hunt.':ready?'Minimum team size met. The captain can lock this roster.':'Invite at least '+(t.min_players-n)+' more player(s).')+'</p><div class="actions">'+(t.is_captain&&open&&!t.locked?'<button class="btn primary" data-action="lock" data-id="'+t.event_id+'" '+(!ready?'disabled':'')+'>Lock roster</button>':'')+(open&&!t.locked?'<button class="btn danger small-btn" data-action="leave" data-id="'+t.event_id+'">'+(t.is_captain?'Disband empty team':'Leave team')+'</button>':'')+'</div>' +scheduleDetails(t,{game:t.game})+rulesDetails(lobbies.find(l=>l.event_id===t.event_id))+playerAnnouncements(t,fresh())+gameCard(t)+(t.game&&fresh()?playerStandings(t.event_id,boards.get(t.event_id)?.data,boards.has(t.event_id)):'')+'</article>'
}
function gameCard(t){
 const g=t.game;
 if(!g)return '';
 if(!fresh())return '<section class="game-box connection-warning" role="status"><div class="eyebrow">Waiting for connection</div><h2>Stop and stay safe.</h2><p>Live hunt status is not confirmed. Do not travel or submit a check-in until you reconnect and the organiser status is refreshed.</p><button class="btn primary" data-action="refresh">Reconnect / refresh</button></section>';
 if(g.closed&&!g.finished)return '<section class="game-box"><div class="eyebrow">Practice ended</div><h2>Practice ended</h2><p>You completed '+g.completed+' / '+g.total+' checkpoints. '+(g.published?'Practice results have been published.':'The organiser is reviewing results.')+' Do not continue to checkpoints.</p></section>';
 if(g.paused&&!g.finished)return '<section class="game-box"><div class="eyebrow">Practice paused</div><h2>Stop and stay safe.</h2><p>The organiser has temporarily paused the hunt. Do not continue travelling to checkpoints. Wait for the organiser to resume. Everyone will need a fresh check-in.</p></section>';
 if(g.finished)return '<section class="game-box"><div class="eyebrow">Hunt complete</div><h2>All '+g.total+' checkpoints found!</h2><p class="muted small">Practice finish recorded at '+esc(new Date(g.finished_at).toLocaleString('en-GB',{timeZone:'Europe/London'}))+' UK time. No cash prizes. '+(g.published?'Final practice results are ready.':'Finish position remains provisional until organiser review.')+'</p></section>';
 return '<section class="game-box"><div class="edit-head"><span class="eyebrow">Current clue</span><span class="tag">'+g.completed+' / '+g.total+' complete</span></div><h2>Checkpoint '+(g.completed+1)+'</h2><p class="clue-copy">'+esc(g.clue)+'</p><div class="progress light"><div style="width:'+100*g.completed/g.total+'%"></div></div><h3>Team check-in</h3><p><b>'+g.checked+' / '+g.required+'</b> players checked in within the last two minutes.</p><p class="small muted">'+(g.self_checked?'Your check-in is currently valid.':'Your check-in is needed.')+' Everyone must use their own phone and be inside the checkpoint. Stay together while answering.</p><button class="btn primary" data-action="gps" data-id="'+t.event_id+'">'+(g.self_checked?'Refresh my GPS check-in':'Check in with GPS')+'</button>'+(g.challenge?'<div class="divider"><span class="eyebrow">Challenge '+(g.index+1)+' of '+g.challenge_count+'</span><h3>'+esc(g.challenge.prompt)+'</h3><p class="muted small">'+esc(g.challenge.instructions)+'</p>'+(g.challenge.type==='photo'?photoPlayerForm({event:t.event_id,visit:g.visit_id,index:g.index,draft:photoDrafts.get(photoKey(t.event_id,g.visit_id,g.index)),preparing:photoPreparing.has(photoKey(t.event_id,g.visit_id,g.index))}):'<form class="form game-answer" data-event="'+t.event_id+'" data-visit="'+g.visit_id+'" data-index="'+g.index+'">'+(g.challenge.type==='qr'?'<p class="small muted">Scan the physical marker while your whole team is together, or type its printed code. QR codes cannot replace GPS check-ins.</p>'+(globalThis.BarcodeDetector&&navigator.mediaDevices?.getUserMedia?'<button type="button" class="btn secondary" data-action="scan-marker" data-id="'+esc(t.event_id)+'">Scan QR with camera</button>':'')+'<label class="field">Printed marker code<input name="answer" required maxlength="80" autocapitalize="characters" spellcheck="false" autocomplete="off" placeholder="HL-…"></label><button class="btn primary">Verify marker</button>':'<label class="field">Your answer<input name="answer" required maxlength="500" autocomplete="off"></label><button class="btn primary">Submit answer</button>')+ '</form>')+'</div>':'<p class="small muted">The challenge unlocks when everyone has checked in. Check-ins expire after two minutes.</p>')+'</section>';
}
function deviceId(){
 const key='huntlocal-practice-browser-id';
 let id=localStorage.getItem(key);
 if(!id){id=crypto.randomUUID();localStorage.setItem(key,id)}
 return id;
}
function gpsPosition(){
 return new Promise((resolve,reject)=>{
  if(!navigator.geolocation)return reject(Error('GPS is unavailable in this browser.'));
  navigator.geolocation.getCurrentPosition(resolve,e=>reject(Error(e.code===1?'Location permission denied. Enable precise location in your browser settings.':e.code===3?'Location timed out. Try outdoors and try again.':'Could not get your location. Check that location services are enabled.')),{enableHighAccuracy:true,maximumAge:0,timeout:20000});
 });
}
function eventCard(l){const joined=teams.some(t=>t.event_id===l.event_id);
return '<article class="card event"><div class="event-top"><span class="tag">'+esc(l.town)+'</span><span class="tag neutral">Free practice</span></div><h3>'+esc(l.title)+'</h3><p class="muted">'+esc(fmt(l.event_date))+' · '+esc(l.start_time.slice(0,5))+' UK time</p><div class="detail"><span>Teams of '+l.min_players+'–'+l.max_players+'</span><span>Max '+l.max_teams+' teams</span></div>' +scheduleDetails(l)+rulesDetails(l)+(joined?'<span class="tag">Your team is registered</span>':'<div class="actions"><button class="btn primary" data-action="create" data-id="'+l.event_id+'">Create team</button><button class="btn secondary" data-action="join" data-id="'+l.event_id+'">Join team</button></div>')+'</article>'}
function chooser(){
 const l=lobbies.find(v=>v.event_id===selection);
 if(!l)return '';
 return '<section class="card section"><div class="edit-head"><div><span class="eyebrow">'+esc(l.town)+' · '+esc(fmt(l.event_date))+'</span><h2>'+(actionMode==='create'?'Create your team':'Join an existing team')+'</h2></div><button class="btn secondary small-btn" data-action="cancel">Cancel</button></div><form id="team-form" class="form"><label class="field">Your player nickname<input name="nickname" maxlength="40" required placeholder="Choose a nickname"></label>'+(actionMode==='create'?'<label class="field">Team name<input name="name" maxlength="60" required placeholder="Team Compass"></label>':'<label class="field">Invite code<input name="code" maxlength="16" minlength="16" pattern="[A-Fa-f0-9]{16}" required placeholder="16-character code" autocapitalize="characters" autocomplete="off"></label>')+rulesAcknowledgement(l)+'<button class="btn primary">'+(actionMode==='create'?'Create team':'Join team')+'</button></form></section>'
}
function dashboard(){let open=lobbies.filter(l=>l.state==='registration');return '<div class="page-title"><div><div class="eyebrow">Practice registration</div><h1>Your team HQ</h1><p class="muted">Create or join a team using your own account.</p></div><button class="btn secondary" data-action="refresh">Refresh teams</button></div>'+banner()+(!fresh()?'<div class="notice err" role="status">Live event status is unavailable. Stop travelling and refresh before continuing.</div>':'')+'<div class="banner">Free practice only. Real location check-ins and server-controlled clues are enabled once the organiser starts your hunt. No cash prizes.</div>'+(teams.length?'<section class="section"><h2>My teams</h2><div class="teamgrid">'+teams.map(teamCard).join('')+'</div></section>':'')+'<section class="section"><h2>Open practice events</h2><div class="grid">'+(open.length?open.map(eventCard).join(''):'<div class="card"><h3>No open practice events</h3><p class="muted">An organiser must open a practice lobby from an event draft.</p></div>')+'</div>'+chooser()+'</section>'}
function render(){renderedFresh=fresh();document.querySelector('#signout').classList.toggle('hidden',!user);app.innerHTML=user?dashboard():login()}
async function run(fn){if(busy)return;busy=true;try{await fn()}catch(e){notice=e.message||'Something went wrong.';error=true}finally{busy=false;render()}}
let polling=false;
function startTimer(){clearInterval(timer);timer=setInterval(async()=>{
 if(!user||busy||polling||selection||document.hidden)return;
 polling=true;
 try{
   const before=JSON.stringify([lobbies,teams,[...boards].map(([id,b])=>[id,b.data])]);await refresh();
   if(busy||before===JSON.stringify([lobbies,teams,[...boards].map(([id,b])=>[id,b.data])])&&renderedFresh===fresh())return;
   const input=document.activeElement,form=input?.closest('.game-answer');
   const draft=form?{visit:form.dataset.visit,index:form.dataset.index,value:input.value,start:input.selectionStart,end:input.selectionEnd}:null;
   render();
   if(draft){const next=Array.from(document.querySelectorAll('.game-answer')).find(f=>f.dataset.visit===draft.visit&&f.dataset.index===draft.index)?.elements.answer;
     if(next){next.value=draft.value;next.focus({preventScroll:true});next.setSelectionRange(draft.start,draft.end)}}
 }catch{/* user can refresh manually if session expired */}finally{polling=false}
},5000)}
// Hide any previously rendered clue even if the network request is hanging.
setInterval(()=>{if(user&&!document.hidden&&renderedFresh!==fresh())render()},1000);
window.addEventListener('offline',()=>{lastSync=0;refreshGeneration++;if(user)render()});
async function reconnect(){
 if(!user||busy||document.hidden)return;
 lastSync=0;render();
 try{await refresh();if(user&&!busy)render()}catch{/* safety screen stays in place */}
}
window.addEventListener('online',reconnect);
document.addEventListener('visibilitychange',()=>{if(!document.hidden&&user)reconnect()});

document.querySelector('#signout').addEventListener('click',()=>run(async()=>{clearInterval(timer);refreshGeneration++;lastSync=0;await api.signOut();user=null;teams=[];lobbies=[];boards.clear();for(const key of photoDrafts.keys())releasePhoto(key);photoPreparing.clear();selection=null;notice='';error=false}));
document.addEventListener('change',async e=>{
 const input=e.target;if(!input.classList.contains('photo-input')||!input.files?.[0]||busy)return;
 const {event,visit,index}=input.dataset,key=photoKey(event,visit,index),owner=user;
 if(!currentPhoto(event,visit,index)||photoPreparing.has(key))return;
 const file=input.files[0];photoPreparing.add(key);render();
 try{const blob=await preparePhoto(file);if(user===owner&&sameVisit(event,visit,index)){releasePhoto(key);photoDrafts.set(key,{blob,url:URL.createObjectURL(blob)});notice='Photo ready. Preview it before submitting.';error=false}}
 catch(e){if(user===owner){notice=e.message;error=true}}
 finally{if(user===owner){photoPreparing.delete(key);render()}}
});
document.addEventListener('click',e=>{const b=e.target.closest('[data-action]');if(!b)return;let a=b.dataset.action;
 if(a==='ack-announcement'){
   const t=teams.find(x=>x.event_id===b.dataset.event);
   if(!fresh()||!t?.announcements?.some(m=>m.id===b.dataset.id))return;
   run(async()=>{await api.ackAnnouncement(t.event_id,b.dataset.id);await refresh();notice='Message acknowledged.';error=false});return;
 }
 if(a==='standings-close'){boards.delete(b.dataset.id);render();return}
 if(a==='standings-open'||a==='standings-refresh'){
   const id=b.dataset.id;if(!teams.some(t=>t.event_id===id&&t.game))return;
   if(!boards.has(id))boards.set(id,{data:null,checked:0});
   run(async()=>{boards.set(id,{data:await api.readLeaderboard(id),checked:Date.now()});notice='';error=false});return;
 }
 if(['photo-discard','photo-submit','photo-retry'].includes(a)){
   const {event,visit,index}=b.dataset,key=photoKey(event,visit,index),draft=photoDrafts.get(key);
   if(busy||photoPreparing.has(key))return;
   if(a==='photo-discard'){releasePhoto(key);render();return}
   if(!currentPhoto(event,visit,index)){render();return}
   if(a==='photo-submit'&&!draft)return;
   b.disabled=true;b.textContent='Submitting evidence…';
   run(async()=>{
     const reservation=await api.beginPhoto(event,visit,Number(index));
     if(!reservation.uploaded){if(!draft)throw Error('No previous upload found. Choose and submit a photo.');await api.uploadPhoto(reservation.path,draft.blob)}
     await api.finishPhoto(event,visit,Number(index),reservation.photo_id);
     releasePhoto(key);await refresh();notice='Photo submitted. Your team has progressed; evidence is pending organiser review.';error=false;
   });return;
 }
 if(a==='scan-marker'){
   const t=teams.find(x=>x.event_id===b.dataset.id),g=t?.game;
   if(busy||!fresh()||g?.challenge?.type!=='qr')return;
   const id=t.event_id,visit=g.visit_id,index=g.index;
   const isCurrent=()=>!!(user&&fresh()&&teams.some(x=>x.event_id===id&&x.game?.visit_id===visit&&x.game?.index===index&&x.game?.challenge?.type==='qr'));
   openMarkerScanner({isCurrent,onResult:code=>{
     if(!isCurrent())return;
     const form=[...document.querySelectorAll('.game-answer')].find(f=>f.dataset.event===id&&f.dataset.visit===visit&&Number(f.dataset.index)===index);
     if(form){form.elements.answer.value=code;form.elements.answer.focus({preventScroll:true});}
   }}).catch(e=>{notice=e.message;error=true;render()});
   return;
 }
 if(a==='gps'){
  if(!fresh()){render();return;}
  const t=teams.find(x=>x.event_id===b.dataset.id);
  if(!t?.game?.visit_id)return;
  b.disabled=true;b.textContent='Getting your location…';
  run(async()=>{const device=deviceId();const position=await gpsPosition();if(!fresh()){await refresh();if(!fresh()||!teams.some(x=>x.event_id===t.event_id&&x.game?.visit_id===t.game.visit_id&&!x.game.paused&&!x.game.closed))throw Error('Your hunt status changed. Refresh and check in again.');}await api.gameCheckIn(t.event_id,t.game.visit_id,position,device);await refresh();notice='Your GPS check-in is recorded. Stay with your team.';error=false});return;
 }
 if(a==='refresh'){run(async()=>{await refresh();notice='Team details refreshed.';error=false});return}
 if(a==='create'||a==='join'){selection=b.dataset.id;actionMode=a;notice='';render();document.getElementById('team-form')?.scrollIntoView({block:'center'});return}
 if(a==='cancel'){selection=null;render();return}
 if(a==='copy'){const t=teams.find(x=>x.id===b.dataset.id);if(t?.invite_code)run(async()=>{await navigator.clipboard.writeText(t.invite_code);notice='Invite code copied.';error=false});return}
 if(a==='lock'){if(!confirm('Lock your roster? No further player changes will be allowed.'))return;run(async()=>{await api.lockPracticeTeam(b.dataset.id);await refresh();notice='Roster locked.';error=false});return}
 if(a==='leave'){if(!confirm('Leave this practice team? An empty captain-led team will be removed.'))return;run(async()=>{await api.leavePracticeTeam(b.dataset.id);await refresh();notice='Team membership removed.';error=false});return}
});
document.addEventListener('submit',e=>{e.preventDefault();const data=Object.fromEntries(new FormData(e.target));
 if(e.target.classList.contains('game-answer')){
 if(!fresh()){render();return;}
 const {event,visit,index}=e.target.dataset;
 const marker=teams.find(t=>t.event_id===event)?.game?.challenge?.type==='qr';
 const answer=marker?normalizeMarkerCode(data.answer):data.answer;
 if(marker&&!answer){notice='Enter a complete HuntLocal marker code or scan the printed QR.';error=true;render();return}
 run(async()=>{const r=await api.gameAnswer(event,visit,Number(index),answer);await refresh();notice=r.correct?'Correct! Your team has progressed.':'Not quite. Wait five seconds and try again.';error=!r.correct});return;
 }
 if(e.target.id==='login-form'){const signup=e.submitter?.name==='signup';run(async()=>{if(signup){await api.signUp(data.email,data.password);notice='Account request submitted. Confirm your email if required, then sign in here.';error=false}else{const signed=await api.signInPlayer(data.email,data.password);await refresh();user=signed;notice='';error=false;startTimer()}});return}
 if(e.target.id==='team-form'){const lobby=lobbies.find(l=>l.event_id===selection);if(!lobby)return;run(async()=>{if(lobby.requires_rules_ack){if(data.rules_ack!=='yes')throw Error('Read and acknowledge these event rules first.');await api.acknowledgePracticeRules(lobby.event_id,lobby.rules_version)}if(actionMode==='create')await api.createPracticeTeam(selection,data.name,data.nickname);else await api.joinPracticeTeam(selection,data.code,data.nickname);selection=null;await refresh();notice='Team membership saved.';error=false})}
});
render();
