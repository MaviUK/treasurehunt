const safeCell=value=>{
 let s=String(value??'');
 // Spreadsheet formula injection protection, including leading whitespace/control characters.
 if(/^[\s\u0000-\u001f]*[=+\-@]/.test(s))s="'"+s;
 return '"'+s.replaceAll('"','""')+'"';
};
export function resultsCsv(event,data){
 if(!data?.published_at)throw Error('Publish practice results before exporting.');
 const rows=[['Event','Area','Date','Rank','Team','Status','Checkpoints completed','Total checkpoints','Finish time (UTC)','Elapsed seconds','Review decision']];
 for(const t of data.teams||[]){
   const status=t.decision==='excluded'?'Excluded':t.finished_at?'Finished':'Incomplete';
   rows.push([event.title,event.town,event.event_date,t.rank??'',t.name,status,t.completed,t.total,t.finished_at??'',t.elapsed_seconds??'',t.decision]);
 }
 return '\ufeff'+rows.map(row=>row.map(safeCell).join(',')).join('\r\n')+'\r\n';
}
export function downloadResults(event,data){
 const blob=new Blob([resultsCsv(event,data)],{type:'text/csv;charset=utf-8'}),url=URL.createObjectURL(blob),a=document.createElement('a');
 a.href=url;a.download='huntlocal-'+String(event.event_date||'practice').replace(/[^0-9-]/g,'')+'-results.csv';
 document.body.append(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),1000);
}
