// Mirrors the database's sorted slot priorities: next assigned count / target.
// Tie-break by saved checkpoint order. Uses integer comparison, not floating point.
export function initialAllocation(checkpoints,teams){
 if(!Number.isInteger(teams)||teams<0||teams>1000||!checkpoints.length||checkpoints.length>100)return null;
 const rows=checkpoints.map((p,i)=>({name:p.name||'Checkpoint '+(i+1),capacity:Number(p.capacity),assigned:0}));
 if(rows.some(p=>!Number.isInteger(p.capacity)||p.capacity<1||p.capacity>1000))return null;
 for(let i=0;i<teams;i++){
   let chosen=0;
   for(let j=1;j<rows.length;j++)if((rows[j].assigned+1)*rows[chosen].capacity<(rows[chosen].assigned+1)*rows[j].capacity)chosen=j;
   rows[chosen].assigned++;
 }
 const total=rows.reduce((n,p)=>n+p.capacity,0);
 return {teams,total,excess:Math.max(0,teams-total),rows};
}
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
export function capacityForecast(checkpoints,maxTeams,lockedTeams=null){
 const f=initialAllocation(checkpoints,maxTeams);
 if(!f)return '<section class="card"><h2>Starting capacity</h2><p class="small muted">Add valid checkpoint capacities and a team limit to forecast the initial allocation.</p></section>';
 const actual=lockedTeams===null?null:initialAllocation(checkpoints,lockedTeams);
 const rowList=rows=>rows.map(p=>'<div class="forecast-row"><div class="edit-head"><b>'+esc(p.name)+'</b><span class="tag '+(p.assigned>p.capacity?'warn':'neutral')+'">'+p.assigned+' / '+p.capacity+' teams</span></div><div class="load-track '+(p.assigned>p.capacity?'over':'')+'"><span style="width:'+Math.min(100,100*p.assigned/p.capacity)+'%"></span></div></div>').join('');
 const warning=f.excess?'<div class="notice err">'+f.excess+' teams would exceed total preferred capacity at full registration. Reduce event size before opening or use more safe, permitted checkpoints.</div>':'<div class="notice">Full registration fits within the configured preferred capacity at the start.</div>';
 return '<section class="card"><h2>Starting capacity</h2><div class="countline"><strong>'+f.teams+' / '+f.total+'</strong><span>teams / total preferred capacity</span></div>'+warning+'<p class="small muted">Draft forecast, not a live crowd count. Later assignments consider projected load and location distance; actual walking conditions may differ.</p><details class="rules-details"><summary>Full-registration forecast by location</summary>'+rowList(f.rows)+'</details>'+(actual?'<p class="small muted">Currently locked: '+actual.teams+' teams'+(actual.excess?' · '+actual.excess+' above preferred capacity':'')+'</p><details class="rules-details"><summary>Forecast with currently locked teams</summary>'+rowList(actual.rows)+'</details>':'')+'</section>';
}
