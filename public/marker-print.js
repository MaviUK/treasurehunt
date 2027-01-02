import {QRCode,QRErrorCorrectLevel} from './vendor/qr-encoder.js';
import {validMarkerCode,displayMarkerCode} from './marker-code.js';
export function markerMatrix(code){
 if(!validMarkerCode(code))throw Error('Generate a valid marker first.');
 const qr=new QRCode(-1,QRErrorCorrectLevel.M);
 qr.addData(code);qr.make();
 return Array.from({length:qr.getModuleCount()},(_,row)=>Array.from({length:qr.getModuleCount()},(_,col)=>qr.isDark(row,col)));
}
function drawMarker(canvas,code){
 const matrix=markerMatrix(code),quiet=4,scale=12,size=(matrix.length+quiet*2)*scale;
 canvas.width=canvas.height=size;
 const context=canvas.getContext('2d');context.fillStyle='#fff';context.fillRect(0,0,size,size);context.fillStyle='#000';
 matrix.forEach((row,y)=>row.forEach((dark,x)=>{if(dark)context.fillRect((x+quiet)*scale,(y+quiet)*scale,scale,scale)}));
}
export function showMarkerSheet(event,markers,{demo=false}={}){
 const existing=document.querySelector('#marker-sheet');if(existing){existing.close();existing.remove()}
 if(!markers.length)throw Error('Add a generated QR marker first.');
 const dialog=document.createElement('dialog');dialog.id='marker-sheet';dialog.className='marker-sheet';
 const top=document.createElement('div');top.className='marker-sheet-toolbar';
 const heading=document.createElement('h2');heading.textContent='Checkpoint markers';top.append(heading);
 const print=document.createElement('button');print.className='btn primary';print.textContent='Print markers';print.type='button';print.onclick=()=>window.print();
 const close=document.createElement('button');close.className='btn secondary';close.textContent='Close';close.type='button';close.onclick=()=>dialog.close();
 top.append(print,close);dialog.append(top);
 const info=document.createElement('p');info.className='muted small marker-sheet-note';info.textContent='Keep these codes private until the event. Use only at permitted, safe locations; remove markers after the hunt. QR codes can be photographed or shared, so GPS checks remain required.';dialog.append(info);
 const list=document.createElement('div');list.className='marker-pages';
 markers.forEach(m=>{
   const article=document.createElement('article');article.className='marker-page';
   const add=(tag,text,cls)=>{const el=document.createElement(tag);el.textContent=text;if(cls)el.className=cls;article.append(el);return el};
   add('p',demo?'DEMO — NOT VALID FOR A REAL HUNT':'HuntLocal · Practice hunt','marker-brand');
   add('h2',event.title);add('p',event.town+' · '+event.event_date);
   add('h3',m.name+' · Challenge '+(m.index+1));
   const canvas=add('canvas','QR marker', 'marker-canvas');canvas.setAttribute('aria-label','QR marker for '+m.name);drawMarker(canvas,m.code);
   add('p',displayMarkerCode(m.code),'marker-text');
   add('p','Scan from Player HQ after everyone checks in. If scanning is unavailable, enter the printed code.');list.append(article);
 });
 dialog.append(list);document.body.append(dialog);dialog.addEventListener('close',()=>dialog.remove(),{once:true});dialog.showModal();
}
