import {newMarkerCode,validMarkerCode} from './marker-code.js';
export function occurrenceDates(date, recurrence, count, interval=14){
  const [y,m,d]=date.split('-').map(Number);
  return Array.from({length:recurrence==='once'?1:count},(_,i)=>{
    let next=new Date(Date.UTC(y,m-1,d));
    if(recurrence==='monthly'){
      next=new Date(Date.UTC(y,m-1+i,1));
      const last=new Date(Date.UTC(next.getUTCFullYear(),next.getUTCMonth()+1,0)).getUTCDate();
      next.setUTCDate(Math.min(d,last));
    }else next.setUTCDate(next.getUTCDate()+i*(recurrence==='weekly'?7:interval));
    return next.toISOString().slice(0,10);
  });
}
export const uid=()=>globalThis.crypto.randomUUID();
export const newChallenge=()=>({id:uid(),type:'text',prompt:'',answer:'',instructions:''});
export const newCheckpoint=()=>({id:uid(),name:'',clue:'',address:'',latitude:'',longitude:'',radius:40,capacity:10,challenges:[newChallenge()]});
export function copyPlan(plan){return plan.map(p=>({...structuredClone(p),id:uid(),challenges:p.challenges.map(c=>({...structuredClone(c),id:uid(),...(c.type==='qr'?{answer:newMarkerCode()}:{} )}))}));}
export function validateDraft(d){
  if(d.min_players<2||d.max_players<d.min_players||d.max_players>20)return 'Team size must be between 2 and 20; maximum cannot be below minimum.';
  if(!d.title.trim()||!d.town.trim()||!d.event_date||!d.start_time)return 'Enter event title, town, date and start time.';
  if(!Number.isInteger(d.max_teams)||d.max_teams<2||d.max_teams>1000)return 'Choose 2–1,000 teams.';
  if(!Number.isInteger(d.prize_pence)||d.prize_pence<0||d.prize_pence>10000000)return 'Prize fund must be between £0 and £100,000.';
  if(d.registration_cutoff_minutes!=null&&(!Number.isInteger(d.registration_cutoff_minutes)||d.registration_cutoff_minutes<5||d.registration_cutoff_minutes>10080))return 'Registration deadline must be 5 minutes to 7 days before start.';
  if(String(d.additional_rules??'').length>2000)return 'Event-specific rules must be at most 2,000 characters.';
  if(d.checkpoints.length>100)return 'Maximum 100 checkpoint drafts.';
  const ids=new Set(),markerCodes=new Set();
  for(const p of d.checkpoints){
    if(!p.name.trim())return 'Every checkpoint needs a name.';
    if(ids.has(p.id))return 'Duplicate checkpoint identity.';ids.add(p.id);
    const hasLat=p.latitude!==''&&p.latitude!==null,hasLon=p.longitude!==''&&p.longitude!==null;
    if(hasLat!==hasLon)return p.name+': enter both coordinates or leave both blank.';
    if(hasLat&&(!Number.isFinite(Number(p.latitude))||Math.abs(Number(p.latitude))>90||!Number.isFinite(Number(p.longitude))||Math.abs(Number(p.longitude))>180))return p.name+': invalid coordinates.';
    if(!Number.isInteger(Number(p.radius))||Number(p.radius)<10||Number(p.radius)>200)return p.name+': radius must be 10–200 metres.';
    if(!Number.isInteger(Number(p.capacity))||Number(p.capacity)<1||Number(p.capacity)>1000)return p.name+': capacity must be 1–1,000 teams.';
    for(const c of p.challenges){if(!['text','observation','photo','qr'].includes(c.type))return 'Invalid challenge type.';if(ids.has(c.id))return 'Duplicate challenge identity.';ids.add(c.id);if(c.type==='qr'&&c.answer){if(!validMarkerCode(c.answer))return p.name+': generate a valid QR marker.';if(markerCodes.has(c.answer))return 'Every QR challenge needs its own code.';markerCodes.add(c.answer);}}
  }
  return '';
}
export function missingItems(d){
  return d.checkpoints.flatMap(p=>{
    const label=p.name||'Unnamed checkpoint', issues=[];
    if(p.latitude===''||p.latitude===null||p.longitude===''||p.longitude===null)issues.push(label+': GPS coordinates missing');
    if(!p.clue.trim())issues.push(label+': destination clue missing');
    if(!p.challenges.length)issues.push(label+': add a challenge');
    p.challenges.forEach(c=>{if(!c.prompt.trim())issues.push(label+': challenge prompt missing');if(c.type==='qr'&&!validMarkerCode(c.answer))issues.push(label+': generate a QR marker');else if(c.type!=='photo'&&!c.answer.trim())issues.push(label+': private answer missing')});
    return issues;
  });
}
