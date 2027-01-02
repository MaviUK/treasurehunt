export const PHOTO_LIMIT=262144;
export const PHOTO_EVENT_LIMIT=1000;
export const PHOTO_BUCKET='huntlocal-practice-photos';
export function validPhotoPath(path){
 return /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$/.test(String(path??''));
}
export function photoBudget(checkpoints,teams){return Math.max(0,Number(teams)||0)*checkpoints.reduce((n,p)=>n+p.challenges.filter(c=>c.type==='photo').length,0)}
export async function validJpeg(blob){
 if(!blob||blob.type.split(';')[0].toLowerCase()!=='image/jpeg'||blob.size<4||blob.size>PHOTO_LIMIT)return false;
 const start=new Uint8Array(await blob.slice(0,3).arrayBuffer()),end=new Uint8Array(await blob.slice(-2).arrayBuffer());
 return start[0]===255&&start[1]===216&&start[2]===255&&end[0]===255&&end[1]===217;
}
export async function preparePhoto(file){
 if(!file||file.size<=0||file.size>20*1024*1024||!/^image\/(jpeg|png|webp|heic|heif)$/i.test(file.type))throw Error('Choose a supported photo under 20 MB (JPEG, PNG, WebP or supported HEIC).');
 const url=URL.createObjectURL(file);let image;
 try{
   image=new Image();image.src=url;await image.decode();
   if(!image.naturalWidth||!image.naturalHeight||image.naturalWidth*image.naturalHeight>50000000)throw Error('Choose a smaller photo.');
   const canvas=document.createElement('canvas'),ctx=canvas.getContext('2d',{alpha:false});
   if(!ctx)throw Error('This browser cannot prepare photos.');
   for(const max of [1280,1024,800,600,480]){
     const ratio=Math.min(1,max/Math.max(image.naturalWidth,image.naturalHeight));
     canvas.width=Math.max(1,Math.round(image.naturalWidth*ratio));canvas.height=Math.max(1,Math.round(image.naturalHeight*ratio));
     ctx.fillStyle='white';ctx.fillRect(0,0,canvas.width,canvas.height);ctx.drawImage(image,0,0,canvas.width,canvas.height);
     for(const q of [.82,.65,.45,.30]){
       const blob=await new Promise(resolve=>canvas.toBlob(resolve,'image/jpeg',q));
       if(blob&&await validJpeg(blob))return blob;
     }
   }
   throw Error('Could not compress this photo to the practice limit. Try another photo.');
 }catch(e){if(e.message==='Choose a smaller photo.'||e.message?.includes('practice limit'))throw e;throw Error('Could not read this photo. Try a normal JPEG from your phone camera.')}
 finally{URL.revokeObjectURL(url)}
}
export async function showEvidenceImage(blob,label){
 if(!await validJpeg(blob))throw Error('The evidence file is not a valid bounded JPEG.');
 const old=document.getElementById('photo-viewer');if(old)old.close();
 const url=URL.createObjectURL(blob),dialog=document.createElement('dialog');dialog.id='photo-viewer';dialog.className='photo-viewer';
 const heading=document.createElement('h2');heading.textContent=label||'Private evidence';
 const button=document.createElement('button');button.type='button';button.className='btn secondary';button.textContent='Close';button.onclick=()=>dialog.close();
 const head=document.createElement('div');head.className='edit-head';head.append(heading,button);
 const img=document.createElement('img');img.alt='Submitted checkpoint evidence';img.src=url;
 const info=document.createElement('p');info.className='small muted';info.textContent='Private practice evidence. Review only the requested object; avoid sharing this image.';
 dialog.append(head,img,info);document.body.append(dialog);
 dialog.addEventListener('close',()=>{URL.revokeObjectURL(url);dialog.remove()},{once:true});
 img.addEventListener('error',()=>{img.remove();info.textContent='This file could not be decoded. Do not approve unreadable evidence.'},{once:true});
 dialog.showModal();
}
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
export function photoPlayerForm({event,visit,index,draft,preparing=false}){
 const target=' data-event="'+esc(event)+'" data-visit="'+esc(visit)+'" data-index="'+esc(index)+'"';
 return '<div class="photo-player"><p class="small muted">Take a photo of the requested object only. Do not include people, number plates or private information. The compressed image, submitter and time are retained privately for organiser review. A photo cannot replace GPS check-ins.</p><label class="field">Choose / take a checkpoint photo<input type="file" class="photo-input" accept="image/jpeg,image/png,image/webp,image/heic,image/heif" capture="environment"'+target+' '+(preparing?'disabled':'')+'></label>'+(preparing?'<p role="status">Preparing photo…</p>':'')+(draft?'<img class="photo-preview" src="'+esc(draft.url)+'" alt="Your selected evidence photo"><p class="small muted">Ready to submit · '+Math.ceil(draft.blob.size/1024)+' KB</p><button type="button" class="btn secondary small-btn" data-action="photo-discard"'+target+'>Discard photo</button>':'')+'<div class="actions"><button type="button" class="btn primary" data-action="photo-submit"'+target+' '+(draft&&!preparing?'':'disabled')+'>Submit photo evidence</button><button type="button" class="btn secondary small-btn" data-action="photo-retry"'+target+' '+(preparing?'disabled':'')+'>Retry previous upload</button></div><p class="small muted">After submission your team can continue. Your finish remains provisional until every required photo is reviewed.</p></div>';
}
