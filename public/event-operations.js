// All timings below are presentation only; the database enforces the cutoff and start.
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const clock=t=>new Date(t).toLocaleString('en-GB',{timeZone:'Europe/London',weekday:'short',day:'numeric',month:'short',hour:'2-digit',minute:'2-digit',timeZoneName:'short'});
export const deadlinePassed=(l,now=Date.now())=>!!l?.registration_closes_at&&Date.parse(l.registration_closes_at)<=now;
export const awaitingScheduledStart=(l,now=Date.now())=>!!l?.scheduled_start_at&&Date.parse(l.scheduled_start_at)>now;
export function scheduleEditor(d,locked=false){
 const values=[['','Manual practice (no enforced time)'],['5','5 minutes before start'],['15','15 minutes before start'],['30','30 minutes before start'],['60','1 hour before start'],['120','2 hours before start'],['1440','1 day before start'],['10080','7 days before start']];
 if(d.registration_cutoff_minutes!=null&&!values.some(([v])=>v===String(d.registration_cutoff_minutes)))values.push([String(d.registration_cutoff_minutes),d.registration_cutoff_minutes+' minutes before start']);
 return '<section class="card section"><h2>Event timing</h2><label class="field">Registration deadline<select data-field="registration_cutoff_minutes" '+(locked?'disabled':'')+'>'+values.map(([v,label])=>'<option value="'+esc(v)+'" '+(String(d.registration_cutoff_minutes??'')===v?'selected':'')+'>'+esc(label)+'</option>').join('')+'</select></label><p class="small muted">Choose manual timing for small practice sessions, or a deadline to enforce the published UK start time and close team registration automatically. The organiser must still start the hunt after confirming safety.</p>'+(locked?'<p class="small muted">Timing is frozen once the lobby opens.</p>':'')+'</section>';
}
export function scheduleDetails(l,{game=null,now=Date.now()}={}){
 if(!l?.scheduled_start_at)return '<p class="small muted">Manual practice timing · organiser starts the hunt.</p>';
 const waiting=awaitingScheduledStart(l,now);
 return '<div class="schedule-info"><span><b>Registration deadline</b> '+esc(clock(l.registration_closes_at))+'</span><span><b>Scheduled start</b> '+esc(clock(l.scheduled_start_at))+'</span>'+(!game?'<p class="small muted">'+(waiting?'Wait until the published start time and organiser release.':'Scheduled time reached. Wait for the organiser to release the first clues.')+'</p>':'')+'</div>';
}
function messageHTML(m,{admin=false,eventId='',fresh=true}={}){
 const safety=m.kind==='safety';
 const status=admin?esc(m.acknowledged||0)+' / '+esc(m.members||0)+' members acknowledged':m.acknowledged?'Acknowledged on this account':!fresh?'Refresh to acknowledge':'';
 return '<article class="announcement '+(safety?'safety-announcement':'')+'" '+(!admin&&fresh&&safety&&!m.acknowledged?'role="alert"':'')+'><div class="edit-head"><b>'+ (safety?'Safety alert':'Organiser update')+'</b><span class="small muted">'+esc(clock(m.sent_at))+'</span></div><p>'+esc(m.message)+'</p><div class="actions"><span class="small muted">'+status+'</span>'+(!admin&&!m.acknowledged&&fresh?'<button type="button" class="btn secondary small-btn" data-action="ack-announcement" data-event="'+esc(eventId)+'" data-id="'+esc(m.id)+'">Acknowledge</button>':'')+'</div></article>';
}
export function playerAnnouncements(t,fresh=true){
 const items=t.announcements||[];
 if(!items.length)return '';
 const newest=items.slice(0,2),older=items.slice(2);
 return '<section class="divider player-announcements"><h3>Organiser messages</h3><p class="small muted">'+(fresh?'Read any safety alert and follow the current hunt status below. Acknowledging confirms receipt only.':'Last received messages. Connection is unavailable; stop and wait for updated instructions.')+'</p>'+newest.map(m=>messageHTML(m,{eventId:t.event_id,fresh})).join('')+(older.length?'<details><summary>Earlier messages ('+older.length+')</summary>'+older.map(m=>messageHTML(m,{eventId:t.event_id,fresh})).join('')+'</details>':'')+'</section>';
}
export function announcementPanel({items=[],active=false,published=false,demo=false,eventId=''}={}){
 return '<section class="card section announcement-panel"><h2>Event announcements</h2><p class="small muted">Only registered team members for this event can read these messages. Connected player screens refresh about every five seconds; background or offline phones may not receive messages. Acknowledgement means the player opened the message and confirmed receipt, not that they followed it.</p>'+(!demo&&!published?'<form class="form announcement-form" data-event="'+esc(eventId)+'"><label class="field">Message type<select name="kind"><option value="update">General event update</option>'+(active?'<option value="safety">Safety alert — pause hunt immediately</option>':'')+'</select></label><label class="field">Announcement<textarea name="message" required minlength="3" maxlength="500" placeholder="Briefing, delay or safety instructions. Do not include secret clues or private information."></textarea></label><button class="btn primary">Send to registered teams</button></form>':'<p class="small muted">'+(demo?'Example messages only. Sign in to send.':'Published event; messages are locked.')+'</p>')+(items.length?'<div class="divider"><h3>Sent messages</h3>'+items.slice(0,5).map(m=>messageHTML(m,{admin:true})).join('')+(items.length>5?'<details><summary>Older messages ('+(items.length-5)+')</summary>'+items.slice(5).map(m=>messageHTML(m,{admin:true})).join('')+'</details>':'')+'</div>':'<p class="small muted">No messages sent yet.</p>')+'</section>';
}
