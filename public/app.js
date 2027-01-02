import * as api from './api.js';
import {scheduleEditor,scheduleDetails,deadlinePassed,awaitingScheduledStart,announcementPanel} from './event-operations.js';
import {photoBudget,PHOTO_EVENT_LIMIT,showEvidenceImage} from './photo-evidence.js';
import {downloadResults} from './results-export.js';
import {capacityForecast} from './capacity.js';
import {STANDARD_PRACTICE_RULES,rulesDetails,preflightForm} from './practice-rules.js';
import {newMarkerCode,validMarkerCode,displayMarkerCode} from './marker-code.js';
import {showMarkerSheet} from './marker-print.js';
import {controlRoom,demoControl,demoEvidence} from './control.js';
import {openCheckpointMap} from './checkpoint-map.js';
import {occurrenceDates,newChallenge,newCheckpoint,copyPlan,validateDraft,missingItems,uid} from './model.js';
const app=document.querySelector('#app');
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const option=(value,text,selected)=>'<option value="'+esc(value)+'" '+(String(value)===String(selected)?'selected':'')+'>'+esc(text)+'</option>';
const fmt=d=>new Date(d+'T12:00:00Z').toLocaleDateString('en-GB',{weekday:'short',day:'numeric',month:'short',year:'numeric',timeZone:'Europe/London'});
const money=p=>new Intl.NumberFormat('en-GB',{style:'currency',currency:'GBP'}).format(Number(p)/100);
const frequency=s=>({once:'One-off',weekly:'Weekly',monthly:'Monthly',custom:'Every '+s.interval_days+' days'}[s.recurrence]);
let mode='login', screen='calendar', series=[],events=[],editing=null,notice='',error=false,dirty=false,busy=false,filter='all',practice=null,practiceLoaded=false;
let controlData=null,controlEvidence=null,controlFilter='all',controlPolling=false;
const today=()=>new Date().toLocaleDateString('en-CA',{timeZone:'Europe/London'});
function banner(){return notice?'<div role="status" class="notice '+(error?'err':'')+'">'+esc(notice)+'</div>':''}
function tell(msg,isError=false){notice=msg;error=isError;render()}
function setScreen(to){if(dirty&&!confirm('Discard unsaved changes?'))return;screen=to;dirty=false;notice='';render();window.scrollTo({top:0})}
function input(label,key,val,opts=''){return '<label class="field">'+esc(label)+'<input data-field="'+key+'" value="'+esc(val)+'" '+opts+'></label>'}
function pInput(label,i,key,val,opts=''){return '<label class="field">'+esc(label)+'<input data-p="'+i+'" data-key="'+key+'" value="'+esc(val)+'" '+opts+'></label>'}
function pText(label,i,key,val){return '<label class="field">'+esc(label)+'<textarea data-p="'+i+'" data-key="'+key+'">'+esc(val)+'</textarea></label>'}
function login(){
  return '<div class="auth-grid"><div class="hero"><div class="eyebrow">Your community. Your adventure.</div><h1>Design the next <em>hunt.</em></h1><p>Create one-off, weekly or monthly events in Bangor and beyond. Set a fresh route, private clues and challenges for every date.</p><div class="actions"><button class="btn primary" data-action="local">Try the event editor</button><a class="btn secondary" href="demo.html">Player walkthrough</a></div></div><section class="card"><h2>Organiser sign in</h2><p class="muted">Access your private Supabase event drafts.</p>'+banner()+'<form id="login-form" class="form"><label class="field">Email<input type="email" name="email" required autocomplete="username"></label><label class="field">Password<input type="password" name="password" required minlength="8" autocomplete="current-password"></label><button type="submit" class="btn primary" '+(busy?'disabled':'')+'>Sign in</button><button type="submit" class="btn secondary" name="signup" value="true" '+(busy?'disabled':'')+'>Create account</button></form><p class="small muted">Accounts require separate organiser approval before they can read or edit events. Free practice is enabled; no cash prize processing.</p></section></div>'
}
function makeLocal(){
  mode='local';screen='calendar';filter='all';const sid=uid();
  series=[{id:sid,title:'The Bangor Dash',town:'Bangor',recurrence:'weekly',interval_days:14}];
  events=occurrenceDates('2027-01-09','weekly',3).map((date,i)=>({id:uid(),series_id:sid,title:'The Bangor Dash',town:'Bangor',event_date:date,start_time:'10:00',max_teams:100,min_players:2,max_players:4,prize_pence:100000,revision:1,state:'draft',checkpoints:[]}));
  notice='This is a temporary local example; no data is uploaded.';render();
}
async function refresh(){if(mode==='live'){const r=await api.readEvents();series=r.series;events=r.events}}
function calendar(){
  const filtered=events.filter(d=>filter==='all'||filter===d.series_id).sort((a,b)=>(a.event_date+a.start_time).localeCompare(b.event_date+b.start_time));
  return '<div class="page-title"><div><div class="eyebrow">Organiser workspace</div><h1>Event calendar</h1><p class="muted">Every event date has its own locations and challenges.</p></div><button class="btn primary" data-action="new-series">New event / series</button></div>'+banner()+'<div class="stat-grid"><div class="card stat"><strong>'+series.length+'</strong><span>Event series</span></div><div class="card stat"><strong>'+events.length+'</strong><span>Event dates</span></div><div class="card stat"><strong>'+new Set(events.map(d=>d.town)).size+'</strong><span>Areas</span></div><div class="card stat"><strong>'+events.reduce((n,e)=>n+e.checkpoints.length,0)+'</strong><span>Draft checkpoints</span></div></div><section class="card"><div class="section-head"><div><h2>Upcoming drafts</h2><p class="muted">Open a date to build or edit its route.</p></div><label class="field">Series<select id="filter">'+option('all','All series',filter)+series.map(s=>option(s.id,s.title+' · '+s.town,filter)).join('')+'</select></label></div><div class="date-list">'+(filtered.length?filtered.map(d=>{
    const day=new Date(d.event_date+'T12:00:00Z'),s=series.find(s=>s.id===d.series_id);
    return '<article class="date-block list-row"><div class="date-tile"><span>'+esc(day.toLocaleDateString('en-GB',{month:'short',year:'numeric',timeZone:'Europe/London'}))+'</span><strong>'+day.getUTCDate()+'</strong></div><div><b>'+esc(d.title)+'</b><p class="small muted">'+esc(d.town)+' · '+esc(fmt(d.event_date))+' · '+esc(d.start_time.slice(0,5))+'</p><div class="chiprow"><span class="tag neutral">'+esc(s?frequency(s):'Event')+'</span><span class="tag neutral">'+d.checkpoints.length+' checkpoints</span><span class="tag neutral">'+d.checkpoints.reduce((n,p)=>n+p.challenges.length,0)+' challenges</span></div></div><button class="btn secondary" data-action="edit" data-id="'+d.id+'">Edit this date</button></article>'
  }).join(''):'<p class="muted">No event dates yet. Create your first Bangor event or a recurring series.</p>')+'</div></section>';
}
function seriesForm(){
  return '<div class="page-title"><div><div class="eyebrow">Event setup</div><h1>Create event dates</h1></div><button class="btn secondary" data-action="calendar">Back</button></div>'+banner()+'<div class="columns"><section class="card"><form id="series-form" class="form"><div class="form-grid"><label class="field">Series / event name<input name="p_title" required maxlength="100" placeholder="The Bangor Dash"></label><label class="field">Town or area<input name="p_town" required maxlength="100" value="Bangor"></label><label class="field">First event date<input name="p_first_date" type="date" required value="'+today()+'"></label><label class="field">Start time (UK)<input name="p_start_time" type="time" required value="10:00"></label><label class="field">Frequency<select name="p_recurrence" id="recurrence">'+['once','weekly','monthly','custom'].map((k,i)=>option(k,['One-off','Weekly','Monthly','Custom interval'][i],'once')).join('')+'</select></label><label id="repeat-count" class="field hidden">Number of dates<input name="p_count" type="number" min="1" max="24" value="6"></label><label id="custom-interval" class="field hidden">Repeat after (days)<input name="p_interval_days" type="number" min="1" max="365" value="14"></label><label class="field">Maximum teams<input name="p_max_teams" type="number" min="2" max="1000" value="100" required></label><label class="field">Minimum team size<input name="p_min_players" type="number" min="2" max="20" value="2" required></label><label class="field">Maximum team size<input name="p_max_players" type="number" min="2" max="20" value="4" required></label><label class="field">Planned prize fund (£)<input name="p_prize_pence" type="number" min="0" max="100000" step=".01" value="0" required></label></div><button class="btn primary" '+(busy?'disabled':'')+'>Create draft dates</button></form></section><aside class="card"><h2>Independent events</h2><p class="muted">Weekly, monthly and custom repeats create separate dates. A date starts with an empty checkpoint list. Edit locations and challenges without changing any other date.</p><div class="divider"><b>No event is published automatically.</b><p class="muted small">All occurrences remain private drafts until the future launch workflow is implemented.</p></div></aside></div>';
}
function challenge(c,i,j){
 const typeLabel={text:'Text answer',observation:'Observation',photo:'Photographic evidence',qr:'QR checkpoint marker'};
 return '<div class="challenge"><div class="edit-head"><h4>Challenge '+(j+1)+'</h4><button type="button" class="btn danger small-btn" data-action="remove-challenge" data-i="'+i+'" data-j="'+j+'">Remove</button></div><div class="form"><label class="field">Challenge type<select data-p="'+i+'" data-c="'+j+'" data-key="type">'+Object.entries(typeLabel).map(([id,label])=>option(id,label,c.type)).join('')+'</select></label><label class="field">Player instructions<textarea data-p="'+i+'" data-c="'+j+'" data-key="prompt" placeholder="What should the team do when they arrive?">'+esc(c.prompt)+'</textarea></label>'+(c.type==='photo'?'<label class="field">Photo requirements (visible to players)<textarea data-p="'+i+'" data-c="'+j+'" data-key="instructions" placeholder="Describe the object or landmark that must be visible">'+esc(c.instructions)+'</textarea></label><p class="small muted">Use a safe public object, not people or private information. All team members must check in first. A submitted photo requires organiser review before final results.</p>':c.type==='qr'?'<div class="marker-editor"><label class="field">Private marker code<input readonly value="'+esc(validMarkerCode(c.answer)?displayMarkerCode(c.answer):'Generate a new marker')+'"></label><p class="small muted">Print only after saving. Each date needs its own code. Players still need all members to check in with GPS.</p><div class="actions"><button type="button" class="btn secondary small-btn" data-action="marker-generate" data-i="'+i+'" data-j="'+j+'" '+(practice?.game?'disabled':'')+'>'+(validMarkerCode(c.answer)?'Regenerate':'Generate marker')+'</button><button type="button" class="btn primary small-btn" data-action="marker-print" data-i="'+i+'" data-j="'+j+'" '+(validMarkerCode(c.answer)?'':'disabled')+'>View / print QR</button></div></div>':'<label class="field">Private accepted answer<input data-p="'+i+'" data-c="'+j+'" data-key="answer" value="'+esc(c.answer)+'" placeholder="Not visible to players"></label>')+'</div></div>';
}
function checkpoint(p,i){
  return '<article class="checkpoint"><div class="edit-head"><h3>Checkpoint '+(i+1)+'</h3><button type="button" class="btn danger small-btn" data-action="remove-point" data-i="'+i+'">Remove</button></div><div class="form">'+pInput('Location name',i,'name',p.name,'placeholder="Landmark or business" maxlength="100" required')+pInput('Address / location notes',i,'address',p.address,'placeholder="Public access and safe approach"')+pText('Destination clue',i,'clue',p.clue)+'<div class="input-2">'+pInput('Latitude',i,'latitude',p.latitude,'type="number" step="any" min="-90" max="90" placeholder="Optional during drafting"')+pInput('Longitude',i,'longitude',p.longitude,'type="number" step="any" min="-180" max="180" placeholder="Optional during drafting"')+pInput('Check-in radius (metres)',i,'radius',p.radius,'type="number" min="10" max="200" required')+pInput('Preferred capacity (teams)',i,'capacity',p.capacity,'type="number" min="1" max="1000" required')+'</div><div class="actions checkpoint-map-actions"><button type="button" class="btn primary small-btn" data-action="checkpoint-map" data-i="'+i+'">Search / choose on map</button><button type="button" class="btn secondary small-btn" data-action="capture-gps" data-i="'+i+'">Use my current location</button></div><p class="small muted">Only use this while standing in the intended safe public checkpoint. Confirm the captured location before saving.</p><div class="divider"><b>Arrival challenges</b><p class="small muted">Players will only see these after all team members have verified their arrival.</p>'+p.challenges.map((c,j)=>challenge(c,i,j)).join('')+'<button type="button" class="btn secondary small-btn" data-action="add-challenge" data-i="'+i+'" style="margin-top:12px">Add challenge</button></div></div></article>';
}
function practicePanel(){
  if(mode!=='live')return '<section class="card"><h2>Practice registration</h2><p class="small muted">Sign in to the connected organiser workspace to open a real test lobby.</p><button class="btn secondary small-btn" data-action="monitor-open">Preview control room</button></section>';
  const l=practice?.lobby,teams=practice?.teams||[],game=practice?.game,expired=deadlinePassed(l),waiting=awaitingScheduledStart(l);
  if(!practiceLoaded)return '<section class="card"><h2>Practice registration</h2><p class="small muted">Loading registration status…</p><button class="btn secondary small-btn" data-action="practice-refresh">Refresh</button></section>';
  return '<section class="card"><h2>Practice registration</h2><p class="small muted">Open a free test lobby using this event’s saved date, team limits and public title. Locations, clues, answers and prize details stay private.</p>'+(l?'<div class="chiprow"><span class="tag '+(l.state==='registration'?'':'neutral')+'">'+(l.state==='registration'?'Registration open':'Registration closed')+'</span><span class="tag neutral">'+teams.length+' / '+l.max_teams+' teams</span></div>'+scheduleDetails(l,{game})+'<p class="small muted">'+l.min_players+'–'+l.max_players+' players per team · '+teams.filter(t=>t.locked).length+' locked rosters</p>'+(l.source_revision!==editing.revision?'<div class="banner">Lobby rules were copied from an earlier draft revision and remain unchanged for fairness.</div>':'')+rulesDetails(l)+teams.map(t=>'<div class="list-row"><div><b>'+esc(t.name)+'</b><span class="small muted">'+t.members+' players'+(l.requires_rules_ack?' · '+(t.acknowledged??0)+' acknowledged rules':'')+'</span></div><span class="tag '+(t.locked?'':'neutral')+'">'+(t.locked?'Ready':'Forming')+'</span></div>').join(''):'<p class="muted small">No practice lobby has been opened.</p>')+'<div class="actions">'+(!game&&!expired?'<button class="btn '+(l?.state==='registration'?'secondary':'primary')+' small-btn" data-action="'+(l?.state==='registration'?'practice-close':'practice-open')+'">'+(l?.state==='registration'?'Close registration':l?'Reopen registration':'Open practice lobby')+'</button>':'')+'<button class="btn secondary small-btn" data-action="practice-refresh">Refresh</button></div><p><a href="play.html">Open player HQ</a></p>'+(!game?(l?'<div class="divider"><h3>Start free practice</h3><p class="small muted">Only locked teams are admitted. The saved route is frozen at start. Text, observation, QR markers and private photo evidence; no cash prizes.</p>'+(waiting?'<div class="banner">Scheduled start time has not arrived. Refresh registration status when it is time to start.</div>':'')+preflightForm(!teams.some(t=>t.locked)||dirty||missingItems(editing).length>0||!editing.checkpoints.length||photoBudget(editing.checkpoints,teams.filter(t=>t.locked).length)>PHOTO_EVENT_LIMIT||waiting)+'</div>':''):'<div class="divider"><h3>'+(game.published?'Practice results published':game.closed?'Practice hunt ended':game.paused?'Practice hunt paused':'Practice hunt started')+'</h3><p><b>'+game.finished+' / '+game.teams+'</b> teams finished · '+game.flagged_checkins+' flagged check-ins</p><p class="small muted">Frozen draft revision '+game.revision+'. Monitor checkpoint load, standings and review evidence in the control room.</p>'+(practice.preflight?'<p class="small muted">Safety checklist recorded for revision '+esc(practice.preflight.revision)+'.</p>':'')+'<button class="btn primary" data-action="monitor-open">Open control room</button></div>')+'</section>'+(l&&!game?announcementPanel({items:practice?.announcements||[],eventId:editing.id}):'');
}
function rulesEditor(d){
 const locked=mode==='live'&&(!practiceLoaded||!!practice?.lobby);
 return '<section class="card section"><h2>Practice rules</h2><p class="small muted">The standard rules apply to every free practice. Additional instructions are visible to signed-in players, so do not include answers, checkpoint clues, private addresses or personal information. Rules are frozen when registration opens.</p><details class="rules-details"><summary>View standard practice rules</summary><div class="rules-text">'+esc(STANDARD_PRACTICE_RULES)+'</div></details><label class="field">Additional event instructions<textarea data-field="additional_rules" maxlength="2000" '+(locked?'readonly':'')+' placeholder="Optional public briefing or meeting arrangements">'+esc(d.additional_rules||'')+'</textarea></label>'+(locked?'<p class="small muted">'+(practice?.lobby?'Registration has opened for this date. The public rules cannot be changed.':'Checking registration status…')+'</p>':'')+'</section>';
}
function photoForecast(d){
 const budget=photoBudget(d.checkpoints,practice?.lobby?.max_teams??d.max_teams);
 if(!budget)return '';
 const locked=practice?.lobby?photoBudget(d.checkpoints,(practice.teams||[]).filter(t=>t.locked).length):null;
 return '<section class="card"><h2>Photo evidence budget</h2><p><b>'+budget.toLocaleString('en-GB')+'</b> possible photos at full registration.</p>'+(locked!==null?'<p>'+locked+' possible from locked rosters.</p>':'')+'<p class="small muted">Practice limit: '+PHOTO_EVENT_LIMIT.toLocaleString('en-GB')+' photos per event, compressed to at most 256 KiB each.</p>'+(budget>PHOTO_EVENT_LIMIT?'<div class="banner">Reduce photo challenges or team capacity before a full event. Start is blocked if locked rosters exceed the photo limit.</div>':'')+'</section>';
}
function editor(){
  const d=editing,issues=missingItems(d);
  return '<div class="page-title"><div><div class="eyebrow">'+esc(d.town)+' · '+esc(fmt(d.event_date))+'</div><h1>'+esc(d.title)+'</h1></div><button class="btn secondary" data-action="calendar">Back</button></div>'+banner()+'<div class="edit-layout"><div><form id="event-form"><div class="sticky-save"><span><b id="save-label">'+(dirty?'Unsaved changes':'Saved draft')+'</b> <span class="muted small">· Revision '+d.revision+'</span></span><button class="btn primary" '+(busy?'disabled':'')+'>Save this event</button></div><section class="card"><h2>Event settings</h2><div class="form-grid">'+input('Event name','title',d.title,'required maxlength="100"')+input('Town / area','town',d.town,'required maxlength="100"')+input('Event date','event_date',d.event_date,'type="date" required '+(practice?.lobby?.scheduled_start_at?'readonly':''))+input('Start time (UK)','start_time',d.start_time.slice(0,5),'type="time" required '+(practice?.lobby?.scheduled_start_at?'readonly':''))+input('Maximum teams','max_teams',d.max_teams,'type="number" min="2" max="1000" required')+input('Minimum team members','min_players',d.min_players,'type="number" min="2" max="20" required')+input('Maximum team members','max_players',d.max_players,'type="number" min="2" max="20" required')+input('Planned prize fund (£)','prize_pence',d.prize_pence/100,'type="number" min="0" max="100000" step=".01" required')+'</div></section>' +scheduleEditor(d,mode==='live'&&(!practiceLoaded||!!practice?.lobby))+rulesEditor(d)+'<section class="card section"><div class="section-head"><div><h2>Locations & challenges</h2><p class="muted">'+d.checkpoints.length+' checkpoints on this date only.</p></div><button type="button" class="btn primary small-btn" data-action="add-point">Add location</button></div>'+(d.checkpoints.map(checkpoint).join('')||'<p class="muted">No locations yet. Add the first landmark and create its clue.</p>')+'<div class="actions"><button type="button" class="btn secondary" data-action="add-point">Add another location</button>'+(d.checkpoints.some(p=>p.challenges.some(c=>c.type==='qr'))?'<button type="button" class="btn secondary" data-action="marker-print-all">Print all QR markers</button>':'')+'</div></section></form></div><aside class="stack side"><section class="card"><h2>Draft readiness</h2><div class="detail"><span>'+d.checkpoints.length+' locations</span><span>'+d.checkpoints.reduce((n,p)=>n+p.challenges.length,0)+' challenges</span></div><div class="divider"><b>Target teams per checkpoint</b><p class="muted">'+(d.checkpoints.length?Math.ceil(d.max_teams/d.checkpoints.length):'—')+'</p></div>'+(d.checkpoints.length?(issues.length?'<div class="banner">'+issues.length+' missing setup items. You may save an incomplete draft.</div>'+issues.slice(0,5).map(x=>'<p class="small muted">'+esc(x)+'</p>').join(''):'<div class="notice">Required location and challenge fields are present.</div>'):'<div class="banner">Add locations and challenges.</div>')+'<p class="small muted">Even a complete draft needs a physical safety survey and security review before launch.</p></section>'+photoForecast(d)+capacityForecast(d.checkpoints,practice?.lobby?.max_teams??d.max_teams,practice?.lobby?(practice.teams||[]).filter(t=>t.locked).length:null)+practicePanel()+'<section class="card"><h2>Reuse a route</h2><p class="muted small">Optionally copy a different draft’s checkpoint plan. Copies have independent identities and can be edited safely.</p><label class="field">Source event<select id="copy-source">'+option('','Choose another date','')+events.filter(x=>x.id!==d.id&&x.checkpoints.length).map(x=>option(x.id,x.title+' · '+fmt(x.event_date),'')).join('')+'</select></label><button class="btn secondary" data-action="copy-plan" style="margin-top:12px">Copy plan</button></section></aside></div>';
}
function render(){
 document.getElementById('auth-nav').classList.toggle('hidden',mode==='login');
 document.getElementById('auth-nav').textContent=mode==='local'?'Exit demo':'Sign out';
 app.innerHTML= (mode==='local'?'<div class="banner">LOCAL EDITOR DEMO · temporary example data only</div>':mode==='live'?'<div class="banner">PRIVATE ORGANISER · Supabase connected · free practice only</div>':'')+(mode==='login'?login():screen==='series'?seriesForm():screen==='editor'?editor():screen==='monitor'?banner()+controlRoom({data:controlData,event:editing,evidence:controlEvidence,filter:controlFilter,demo:mode==='local'}):calendar());
}
async function run(fn){if(busy)return;busy=true;try{await fn()}catch(e){notice=e.message||'Something went wrong.';error=true}finally{busy=false;render()}}
document.getElementById('home-nav').addEventListener('click',()=>mode==='login'?render():setScreen('calendar'));
document.getElementById('auth-nav').addEventListener('click',()=>run(async()=>{if(dirty&&!confirm('Discard unsaved changes?'))return;if(mode==='live')await api.signOut();mode='login';notice='';dirty=false;editing=null;series=[];events=[];screen='calendar'}));
document.addEventListener('input',e=>{
 const el=e.target;if(!editing||screen!=='editor')return;
 if(el.dataset.field){const key=el.dataset.field;editing[key]=['max_teams','min_players','max_players'].includes(key)?Number(el.value):key==='prize_pence'?Math.round(Number(el.value)*100):key==='registration_cutoff_minutes'?(el.value===''?null:Number(el.value)):el.value;dirty=true}
 if(el.dataset.p!==undefined){let p=editing.checkpoints[Number(el.dataset.p)];let target=el.dataset.c!==undefined?p.challenges[Number(el.dataset.c)]:p;target[el.dataset.key]=['radius','capacity'].includes(el.dataset.key)?Number(el.value):el.value;dirty=true}
 if(dirty){const label=document.getElementById('save-label');if(label)label.textContent='Unsaved changes'}
});
document.addEventListener('change',e=>{
 const el=e.target;if(el.id==='filter'){filter=el.value;render()}
 if(el.id==='monitor-filter'){controlFilter=el.value;render()}
 if(el.id==='recurrence'){document.getElementById('repeat-count').classList.toggle('hidden',el.value==='once');document.getElementById('custom-interval').classList.toggle('hidden',el.value!=='custom')}
 if(el.dataset.key==='type'&&el.dataset.c!==undefined){const c=editing.checkpoints[Number(el.dataset.p)].challenges[Number(el.dataset.c)];c.type=el.value;c.answer=c.type==='qr'?newMarkerCode():'';if(c.type==='qr'&&!c.prompt.trim())c.prompt='Find and scan the HuntLocal checkpoint marker.';c.instructions='';dirty=true;render()}
});
document.addEventListener('click',e=>{
 const button=e.target.closest('[data-action]');if(!button)return;const action=button.dataset.action;
 if(action==='local'){makeLocal();return}
 if(action==='calendar'){setScreen('calendar');return}
 if(action==='new-series'){setScreen('series');return}
 if(action==='edit'){editing=structuredClone(events.find(d=>d.id===button.dataset.id));screen='editor';dirty=false;notice='';practice=null;practiceLoaded=mode!=='live';render();window.scrollTo({top:0});if(mode==='live')run(async()=>{practice=await api.readPracticeSummary(editing.id);practiceLoaded=true});return}
 if(action==='monitor-open'&&editing&&screen==='editor'){
   if(busy)return;
   if(dirty&&!confirm('Leave the editor without saving these draft edits? The control room uses the frozen event route.'))return;
   if(dirty){editing=structuredClone(events.find(d=>d.id===editing.id));dirty=false}
   screen='monitor';controlData=null;controlEvidence=null;controlFilter='all';notice='';error=false;render();window.scrollTo({top:0});
   if(mode==='local'){controlData=demoControl();render()}else run(async()=>{controlData=await api.readGameControl(editing.id)});
   return;
 }
 if(screen==='monitor'&&editing){
   if(action==='monitor-back'){screen='editor';controlEvidence=null;notice='';render();if(mode==='live')run(async()=>{practice=await api.readPracticeSummary(editing.id);practiceLoaded=true});return}
   if(action==='monitor-evidence-close'){controlEvidence=null;render();return}
   if(action==='monitor-team'){
     const team=controlData?.teams?.find(t=>t.team_id===button.dataset.id);
     if(!team)return;
     if(mode==='local'){controlEvidence=demoEvidence(team);render();document.querySelector('.evidence-panel')?.scrollIntoView({block:'start'});return}
     run(async()=>{controlEvidence=await api.readTeamEvidence(editing.id,team.team_id)}).then(()=>document.querySelector('.evidence-panel')?.scrollIntoView({block:'start'}));return;
   }
   if(mode==='local'||busy)return;
   if(action==='monitor-photo-view'){
     const photo=controlEvidence?.visits?.flatMap(v=>v.photos||[]).find(p=>p.photo_id===button.dataset.id);
     if(photo?.path)run(async()=>{await showEvidenceImage(await api.readPhoto(photo.path),'Checkpoint photo · '+photo.nickname)});return;
   }
   if(action==='monitor-export'){
     if(controlData?.published_at&&practice?.lobby)run(async()=>{downloadResults(practice.lobby,controlData);notice='Final results CSV prepared.';error=false});return;
   }
   if(action==='monitor-photo-remove'){
     if(!controlData?.published_at||!confirm('Permanently delete all stored photo files for this event? Review decisions and results stay locked. Only do this when evidence is no longer required.'))return;
     run(async()=>{const id=editing.id,paths=await api.photoCleanupList(id);
       for(let i=0;i<paths.length;i+=50)await api.removePhotos(paths.slice(i,i+50));
       const remaining=await api.photoCleanupList(id);controlData=await api.readGameControl(id);if(controlEvidence)controlEvidence=await api.readTeamEvidence(id,controlEvidence.team_id);
       notice=remaining.length?remaining.length+' photo files remain; retry cleanup.':'Stored event photo files removed. Review history retained.';error=!!remaining.length;
     });return;
   }
   if(action==='monitor-refresh'){run(async()=>{controlData=await api.readGameControl(editing.id);if(controlEvidence)controlEvidence=await api.readTeamEvidence(editing.id,controlEvidence.team_id);notice='Control room refreshed.';error=false});return}
   if(action==='monitor-pause'&&!confirm('Pause the hunt immediately? All teams must stop travelling until you resume.'))return;
   if(action==='monitor-resume'&&!confirm('Resume now? All teams require fresh GPS check-ins.'))return;
   if(action==='monitor-stop'&&!confirm('End this practice hunt permanently? Unfinished teams cannot continue. You can review finishing teams before publishing.'))return;
   if(action==='monitor-publish'&&!confirm('Publish and lock these practice results? The standings will become final for event participants. No prizes will be paid.'))return;
   if(['monitor-pause','monitor-resume','monitor-stop','monitor-publish'].includes(action)){
     run(async()=>{const id=editing.id;
       if(action==='monitor-stop')await api.closePracticeGame(id);
       else if(action==='monitor-publish')await api.publishPracticeResults(id);
       else await api.pausePracticeGame(id,action==='monitor-pause');
       controlData=await api.readGameControl(id);if(controlEvidence)controlEvidence=await api.readTeamEvidence(id,controlEvidence.team_id);
       notice=action==='monitor-stop'?'Hunt ended. Review unresolved finishers before publication.':action==='monitor-publish'?'Practice results published and locked.':action==='monitor-pause'?'Hunt paused.':'Hunt resumed.';error=false;
     });return;
   }
   return;
 }
 if(!editing||screen!=='editor')return;
 if(['practice-open','practice-close','practice-refresh','practice-pause','practice-resume'].includes(action)){
   if(mode!=='live')return;
   if(!['practice-refresh','practice-pause','practice-resume'].includes(action)&&dirty){tell('Save the event draft before changing the practice lobby.',true);return}
   if(action==='practice-pause'&&!confirm('Pause the hunt immediately? Players will be unable to check in or answer.'))return;
   if(action==='practice-resume'&&!confirm('Resume the hunt? All players must check in again.'))return;
   if(action==='practice-open'&&!confirm('Open free practice registration? Signed-in players will see the saved event title, town, date and team limits. No prize or hidden clues will be published.'))return;
   if(action==='practice-close'&&!confirm('Close practice registration? Existing team rosters will remain visible to their members.'))return;
   run(async()=>{const id=editing.id;if(action==='practice-pause'||action==='practice-resume')await api.pausePracticeGame(id,action==='practice-pause');else if(action!=='practice-refresh')await api.setPracticeLobby(id,action==='practice-open');practice=await api.readPracticeSummary(id);practiceLoaded=true;notice=action==='practice-pause'?'Practice hunt paused.':action==='practice-resume'?'Practice hunt resumed.':action==='practice-start'?'Practice hunt started. Teams now have their first clues.':action==='practice-open'?'Practice registration opened.':action==='practice-close'?'Practice registration closed.':'Registrations refreshed.';error=false});return
 }
 if(action==='marker-generate'){
   if(busy||practice?.game)return;
   const c=editing.checkpoints[Number(button.dataset.i)]?.challenges[Number(button.dataset.j)];
   if(c?.type!=='qr')return;
   if(validMarkerCode(c.answer)&&!confirm('Replace this marker code? Any previously printed copy will stop working once you save and start the event.'))return;
   c.answer=newMarkerCode();dirty=true;notice='New marker generated. Save this event before printing.';error=false;render();return;
 }
 if(action==='marker-print'||action==='marker-print-all'){
   if(busy)return;
   if(mode==='live'&&(!practiceLoaded||dirty)){tell('Save the event and wait for the current registration status before printing.',true);return}
   if(mode==='live'&&practice?.game&&practice.game.revision!==editing.revision){tell('The started hunt uses an earlier frozen revision. Do not print markers from this edited draft.',true);return}
   const markers=editing.checkpoints.flatMap((p,i)=>p.challenges.map((c,j)=>({name:p.name||'Checkpoint '+(i+1),index:j,code:c.answer,type:c.type,i,j}))).filter(m=>m.type==='qr'&&(action==='marker-print-all'||m.i===Number(button.dataset.i)&&m.j===Number(button.dataset.j)));
   if(!markers.length||markers.some(m=>!validMarkerCode(m.code))){tell('Generate every selected QR marker first.',true);return}
   showMarkerSheet(editing,markers,{demo:mode==='local'});return;
 }
 if(action==='checkpoint-map'){
   if(busy)return;
   const point=editing.checkpoints[Number(button.dataset.i)],eventId=editing.id;
   if(!point)return;
   openCheckpointMap({point,town:editing.town,search:mode==='live'?api.searchCheckpointAddress:null,onApply:location=>{
     if(!editing||editing.id!==eventId||!editing.checkpoints.includes(point))return;
     point.latitude=location.latitude;point.longitude=location.longitude;point.radius=location.radius;
     if(location.address&&!String(point.address||'').trim())point.address=location.address;
     if(location.address&&!String(point.name||'').trim())point.name=location.address.split(',')[0].slice(0,100);
     dirty=true;notice='Checkpoint pin and radius selected. Save the event draft to keep them.';error=false;render();
   }});
   return;
 }
 if(action==='capture-gps'){
   const point=editing.checkpoints[Number(button.dataset.i)],eventId=editing.id;
   if(!navigator.geolocation){tell('Location service is unavailable in this browser.',true);return}
   button.disabled=true;button.textContent='Getting GPS…';
   run(async()=>{
     const pos=await new Promise((resolve,reject)=>navigator.geolocation.getCurrentPosition(resolve,e=>reject(Error(e.code===1?'Allow precise location in your browser settings.':'GPS fix unavailable. Try outdoors.')),{enableHighAccuracy:true,maximumAge:0,timeout:20000}));
     if(!editing||editing.id!==eventId||!editing.checkpoints.includes(point))return;
     const accuracy=Math.ceil(pos.coords.accuracy);
     if(accuracy>30)throw Error('GPS accuracy is '+accuracy+'m. Try outdoors for a more precise fix.');
     if(!confirm('Capture this checkpoint at your current position (estimated accuracy '+accuracy+'m)? Verify that it is a safe public location.'))return;
     point.latitude=String(pos.coords.latitude);point.longitude=String(pos.coords.longitude);dirty=true;
     notice='Location captured (estimated GPS accuracy '+accuracy+'m). Save the draft when ready.';error=false;
   });return;
 }
 if(action==='add-point'){if(editing.checkpoints.length>=100){tell('Maximum 100 draft locations.',true);return}editing.checkpoints.push(newCheckpoint());dirty=true}
 if(action==='remove-point'){if(!confirm('Remove this checkpoint and its challenges from this draft?'))return;editing.checkpoints.splice(Number(button.dataset.i),1);dirty=true}
 if(action==='add-challenge'){editing.checkpoints[Number(button.dataset.i)].challenges.push(newChallenge());dirty=true}
 if(action==='remove-challenge'){editing.checkpoints[Number(button.dataset.i)].challenges.splice(Number(button.dataset.j),1);dirty=true}
 if(action==='copy-plan'){const source=events.find(x=>x.id===document.getElementById('copy-source').value);if(!source){tell('Choose a source event first.',true);return}if(editing.checkpoints.length&&!confirm('Replace this draft’s checkpoint plan with a copy?'))return;editing.checkpoints=copyPlan(source.checkpoints);dirty=true}
 notice='';render()
});
document.addEventListener('submit',e=>{
 e.preventDefault();const f=new FormData(e.target),data=Object.fromEntries(f);
 if(e.target.classList.contains('announcement-form')){
   if(mode!=='live'||busy||!editing||e.target.dataset.event!==editing.id)return;
   if(data.kind!=='update'&&data.kind!=='safety')return;
   if(!confirm(data.kind==='safety'?'Pause this hunt now and send a safety alert? Teams cannot continue until you manually resume.':'Send this message to the registered team members for this event?'))return;
   run(async()=>{await api.postAnnouncement(editing.id,data.kind,data.message);
     if(screen==='monitor'){controlData=await api.readGameControl(editing.id);if(controlEvidence)controlEvidence=await api.readTeamEvidence(editing.id,controlEvidence.team_id)}
     else{practice=await api.readPracticeSummary(editing.id);practiceLoaded=true}
     notice=data.kind==='safety'?'Hunt paused and safety alert recorded. Verify acknowledgement and contact anyone offline.':'Announcement recorded. Connected players will see it on refresh.';error=false;
   });return;
 }
 if(e.target.id==='practice-start-form'){
   if(mode!=='live'||screen!=='editor'||busy||!practiceLoaded||practice?.game||dirty||!practice?.teams?.some(t=>t.locked)||missingItems(editing).length||!editing.checkpoints.length||photoBudget(editing.checkpoints,practice.teams.filter(t=>t.locked).length)>PHOTO_EVENT_LIMIT||awaitingScheduledStart(practice.lobby))return;
   const checks={safe_route:data.safe_route==='yes',markers:data.markers==='yes',briefed:data.briefed==='yes'};
   if(!Object.values(checks).every(Boolean)){tell('Confirm all safety checks before starting.',true);return}
   if(!confirm('Start this free practice hunt now? Registration closes, eligible locked rosters enter, and the saved route is frozen. No cash prizes.'))return;
   run(async()=>{await api.confirmPracticePreflight(editing.id,editing.revision,checks);await api.startPracticeGame(editing.id);practice=await api.readPracticeSummary(editing.id);practiceLoaded=true;notice='Practice hunt started. Players can open their first clue.';error=false});return;
 }
 if(e.target.classList.contains('photo-review-form')){
   if(mode!=='live'||screen!=='monitor'||busy||!controlEvidence||!controlData?.closed_at||controlData.published_at)return;
   const photo=controlEvidence.visits?.flatMap(v=>v.photos||[]).find(p=>p.photo_id===e.target.dataset.id);
   if(!photo||!confirm('Record this photo review decision in the private audit history?'))return;
   run(async()=>{const id=editing.id;await api.reviewPhoto(id,photo.photo_id,data.decision,data.reason);controlData=await api.readGameControl(id);controlEvidence=await api.readTeamEvidence(id,controlEvidence.team_id);notice='Photo review recorded.';error=false});return;
 }
 if(e.target.id==='review-team-form'){
   if(mode!=='live'||screen!=='monitor'||busy||!controlEvidence)return;
   const id=editing.id,team=e.target.dataset.team;
   if(!confirm('Record this private result decision? It will be retained in the audit history.'))return;
   run(async()=>{await api.reviewPracticeTeam(id,team,data.decision,data.reason);controlData=await api.readGameControl(id);controlEvidence=await api.readTeamEvidence(id,team);notice='Review decision recorded.';error=false});return;
 }
 if(e.target.id==='login-form'){
   const signingUp=e.submitter?.name==='signup';run(async()=>{if(signingUp){await api.signUp(data.email,data.password);notice='Account request submitted. Confirm your email if instructed; ask the owner to grant organiser access.';error=false}else{await api.signIn(data.email,data.password);mode='live';screen='calendar';notice='';error=false;await refresh()}});return
 }
 if(e.target.id==='series-form'){
   const p={...data};for(const k of ['p_interval_days','p_count','p_max_teams','p_min_players','p_max_players'])p[k]=Number(p[k]);p.p_prize_pence=Math.round(Number(p.p_prize_pence)*100);if(p.p_min_players>p.p_max_players){notice='Maximum team size must be at least the minimum.';error=true;document.querySelector('#series-form').insertAdjacentHTML('beforeend',banner());return}
   run(async()=>{if(mode==='live'){await api.createSeries(p);await refresh()}else{const sid=uid();series.push({id:sid,title:p.p_title,town:p.p_town,recurrence:p.p_recurrence,interval_days:p.p_interval_days});events.push(...occurrenceDates(p.p_first_date,p.p_recurrence,p.p_count,p.p_interval_days).map(date=>({id:uid(),series_id:sid,title:p.p_title,town:p.p_town,event_date:date,start_time:p.p_start_time,max_teams:p.p_max_teams,min_players:p.p_min_players,max_players:p.p_max_players,prize_pence:p.p_prize_pence,revision:1,state:'draft',checkpoints:[]})))}screen='calendar';filter='all';notice='Independent draft dates created.';error=false});return
 }
 if(e.target.id==='event-form'){
   const issue=validateDraft(editing);if(issue){tell(issue,true);return}
   run(async()=>{const saved=mode==='live'?await api.saveEvent(editing):{...structuredClone(editing),revision:editing.revision+1};events=events.map(x=>x.id===saved.id?saved:x);editing=structuredClone(saved);dirty=false;notice='Saved this event only. Other dates are unchanged.';error=false});return
 }
});
setInterval(async()=>{
 if(mode!=='live'||screen!=='monitor'||!editing||busy||controlPolling||controlEvidence||document.hidden||controlData?.published_at||document.querySelector('.announcement-form textarea')?.value.trim()||document.activeElement?.closest('.announcement-form'))return;
 controlPolling=true;const id=editing.id;
 try{const next=await api.readGameControl(id);if(screen==='monitor'&&editing?.id===id&&!busy&&!controlEvidence&&!document.querySelector('.announcement-form textarea')?.value.trim()&&!document.activeElement?.closest('.announcement-form')&&JSON.stringify(next)!==JSON.stringify(controlData)){controlData=next;render()}}catch{}finally{controlPolling=false}
},10000);
window.addEventListener('beforeunload',e=>{if(dirty){e.preventDefault();e.returnValue=''}});
render();
