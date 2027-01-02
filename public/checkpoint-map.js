// Private, on-demand organiser map. Public tiles are requested by the browser, never prefetched.
// Keep the provider replaceable in one place.
const TILE_URL='https://tile.openstreetmap.org/{z}/{x}/{y}.png';
const LEAFLET_CSS='https://cdn.jsdelivr.net/npm/leaflet@1.9.4/dist/leaflet.css';
const LEAFLET_JS='https://cdn.jsdelivr.net/npm/leaflet@1.9.4/dist/leaflet.js';
let leafletPromise;
let openDialog=null;
function ensureLeaflet(){
 if(globalThis.L)return Promise.resolve(globalThis.L);
 if(leafletPromise)return leafletPromise;
 leafletPromise=new Promise((resolve,reject)=>{
   const css=document.createElement('link');css.rel='stylesheet';css.href=LEAFLET_CSS;css.integrity='sha256-p4NxAoJBhIIN+hmNHrzRCf9tD/miZyoHS5obTRR9BMY=';css.crossOrigin='anonymous';
   const script=document.createElement('script');script.src=LEAFLET_JS;script.integrity='sha256-20nQCchB9co0qIjJZRGuk2/Z9VM+kNiyxNV1lvTlZBo=';script.crossOrigin='anonymous';
   let finished=false;
   const failed=()=>{if(finished)return;finished=true;clearTimeout(timeout);script.remove();css.remove();leafletPromise=null;reject(Error('Map library unavailable. You can enter coordinates or search instead.'));};
   const timeout=setTimeout(failed,12000);
   script.onerror=failed;css.onerror=failed;script.onload=()=>{if(finished)return;if(!globalThis.L)return failed();finished=true;clearTimeout(timeout);resolve(globalThis.L)};
   document.head.append(css,script);
 });
 return leafletPromise;
}
export function coordinates(lat,lon){
 if(lat===null||lon===null||lat===undefined||lon===undefined||(typeof lat==='string'&&!lat.trim())||(typeof lon==='string'&&!lon.trim()))return null;
 if(!['number','string'].includes(typeof lat)||!['number','string'].includes(typeof lon))return null;
 const latitude=Number(lat),longitude=Number(lon);
 return Number.isFinite(latitude)&&Number.isFinite(longitude)&&Math.abs(latitude)<=90&&Math.abs(longitude)<=180?{latitude,longitude}:null;
}
export function validRadius(value){
 if(value===null||value===undefined||String(value).trim()==='')return null;
 const n=Number(value);return Number.isInteger(n)&&n>=10&&n<=200?n:null;
}
export function initialViewport(point,town){
 const selected=coordinates(point?.latitude,point?.longitude);
 if(selected)return {center:[selected.latitude,selected.longitude],zoom:17};
 if(/^bangor(?:,?\s+(?:county down|co\.? down|northern ireland))?$/i.test(String(town).trim()))return {center:[54.660845,-5.668005],zoom:14};
 return {center:[54.5,-4],zoom:6};
}
function getGPS(){
 return new Promise((resolve,reject)=>{
   if(!navigator.geolocation)return reject(Error('Location services are unavailable in this browser.'));
   navigator.geolocation.getCurrentPosition(resolve,e=>reject(Error(e.code===1?'Allow precise location in your browser settings.':'Could not get a GPS fix. Try outdoors.')),{enableHighAccuracy:true,maximumAge:0,timeout:20000});
 });
}
export function openCheckpointMap({point,town,search,onApply}){
 if(openDialog)return;
 const dialog=document.createElement('dialog');
 dialog.className='checkpoint-map-dialog';
 dialog.setAttribute('aria-labelledby','map-title');
 dialog.innerHTML=`
  <div class="map-dialog-head"><div><h2 id="map-title">Set checkpoint location</h2><p class="small muted">Find a public landmark, tap the map or use your phone’s GPS.</p></div><button type="button" class="btn secondary small-btn" data-map="close" aria-label="Close map">Close</button></div>
  <div class="map-dialog-body">
    <form class="map-search-form" id="checkpoint-search"><label class="field">Address, postcode or landmark<input name="query" maxlength="200" required minlength="3" autocomplete="off" placeholder="e.g. Bangor Castle, Bangor"></label><div class="map-search-actions"><button class="btn primary" type="submit">Search</button><button type="button" class="btn secondary" data-map="gps">Use my current location</button></div></form>
    <p class="small muted map-source">Address lookup powered by <a href="https://www.geoapify.com/" target="_blank" rel="noopener">Geoapify</a>; map data © <a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener">OpenStreetMap contributors</a>. Search only public checkpoints.</p>
    <div class="map-results" aria-label="Address results"></div>
    <p class="map-status small muted" role="status" aria-live="polite">Loading map…</p>
    <div class="checkpoint-map" aria-label="Interactive checkpoint map"></div>
    <p class="small muted">Tap or drag the pin to a safe public spot. The shaded circle is the allowed GPS check-in area. <a href="https://www.openstreetmap.org/fixthemap" target="_blank" rel="noopener">Report a map issue</a>.</p>
    <div class="map-coordinates"><label class="field">Latitude<input type="number" min="-90" max="90" step="any" data-coordinate="lat"></label><label class="field">Longitude<input type="number" min="-180" max="180" step="any" data-coordinate="lon"></label><label class="field">Radius (m)<input type="number" min="10" max="200" step="1" inputmode="numeric" data-coordinate="radius"></label></div>
    <p class="small muted map-location-name" aria-live="polite"></p>
  </div>
  <div class="map-dialog-footer"><button type="button" class="btn secondary" data-map="close">Cancel</button><button type="button" class="btn primary" data-map="apply">Use this checkpoint</button></div>`;
 document.body.append(dialog);openDialog=dialog;
 const $=q=>dialog.querySelector(q);
 const status=$('.map-status'),resultList=$('.map-results'),lat=$('[data-coordinate="lat"]'),lon=$('[data-coordinate="lon"]'),radius=$('[data-coordinate="radius"]'),apply=$('[data-map="apply"]'),locationName=$('.map-location-name'),gps=$('[data-map="gps"]'),query=$('[name="query"]');
 let selected=coordinates(point.latitude,point.longitude),selectedAddress='',map=null,marker=null,circle=null,L=null,closed=false,searching=false;
 const viewport=initialViewport(point,town);
 radius.value=validRadius(point.radius)||40;
 if(selected){lat.value=selected.latitude;lon.value=selected.longitude}
 query.value=[String(point.name||'').trim(),String(town||'').trim()].filter((s,i,arr)=>s&&arr.indexOf(s)===i).join(', ').slice(0,200);
 function updateStatus(message,isError=false){if(closed)return;status.textContent=message;status.classList.toggle('map-error',isError)}
 function syncPreview({pan=false,dragging=false}={}){
   const r=validRadius(radius.value);
   apply.disabled=!selected||!r;
   locationName.textContent=selected?(selectedAddress?'Search result: '+selectedAddress:'Coordinates selected. Confirm the exact public access point.'):'No checkpoint selected yet.';
   if(!map)return;
   if(!selected){
     if(marker){marker.remove();marker=null}if(circle){circle.remove();circle=null}return;
   }
   const coords=[selected.latitude,selected.longitude];
   if(!marker){
     marker=L.marker(coords,{draggable:true,title:'Drag to adjust checkpoint'}).addTo(map);
     marker.on('drag',()=>{const p=marker.getLatLng();select(p.lat,p.lng,{preserveView:true,source:'pin',dragging:true})});
     marker.on('dragend',()=>updateStatus('Pin moved. Confirm the safe public location.'));
   }else if(!dragging&&!marker.getLatLng().equals(coords))marker.setLatLng(coords);
   if(r){if(!circle)circle=L.circle(coords,{radius:r,color:'#087c52',weight:2,fillColor:'#13a970',fillOpacity:.21,interactive:false}).addTo(map);else circle.setLatLng(coords).setRadius(r)}
   else if(circle){circle.remove();circle=null}
   if(pan)map.setView(coords,Math.max(map.getZoom(),17));
 }
 function select(a,b,{address='',preserveView=false,source='manual',dragging=false}={}){
   const p=coordinates(a,b);if(!p)return;
   selected=p;selectedAddress=address;
   lat.value=p.latitude.toFixed(6);lon.value=p.longitude.toFixed(6);
   // Save precisely the displayed coordinates, so the visible pin and saved location agree.
   selected=coordinates(lat.value,lon.value);
   if(dragging&&circle)circle.setLatLng([selected.latitude,selected.longitude]);
   syncPreview({pan:!preserveView,dragging});
   if(source==='map')updateStatus('Pin placed. Drag to fine-tune the checkpoint.');
 }
 function manual(){
   selected=coordinates(lat.value,lon.value);selectedAddress='';
   syncPreview();
 }
 lat.addEventListener('input',manual);lon.addEventListener('input',manual);
 lat.addEventListener('change',()=>{if(selected)syncPreview({pan:true})});lon.addEventListener('change',()=>{if(selected)syncPreview({pan:true})});
 radius.addEventListener('input',()=>syncPreview());
 dialog.addEventListener('close',()=>{
   closed=true;if(map)map.remove();openDialog=null;dialog.remove();
 },{once:true});
 dialog.querySelectorAll('[data-map="close"]').forEach(b=>b.addEventListener('click',()=>dialog.close()));
 apply.addEventListener('click',()=>{
   if(!selected||!validRadius(radius.value))return;
   const result={latitude:String(selected.latitude),longitude:String(selected.longitude),radius:validRadius(radius.value),address:selectedAddress};
   dialog.close();onApply(result);
 });
 gps.addEventListener('click',async()=>{
   gps.disabled=true;updateStatus('Getting your current location…');
   try{
     const pos=await getGPS();if(closed)return;
     const accuracy=Math.ceil(pos.coords.accuracy);
     if(!Number.isFinite(accuracy)||accuracy>30)throw Error('GPS is not accurate enough ('+accuracy+'m). Try outdoors or select a pin manually.');
     select(pos.coords.latitude,pos.coords.longitude);
     updateStatus('GPS captured, estimated accuracy '+accuracy+'m. Confirm the exact public access point.');
   }catch(e){updateStatus(e.message,true)}finally{gps.disabled=false}
 });
 const searchForm=$('#checkpoint-search');
 if(!search){searchForm.querySelector('[type="submit"]').disabled=true;query.disabled=true;query.placeholder='Sign in to search addresses';}
 searchForm.addEventListener('submit',async e=>{
   e.preventDefault();e.stopPropagation();
   if(!search||searching||closed)return;
   const text=query.value.trim();if(text.length<3)return updateStatus('Enter at least three characters.',true);
   searching=true;const button=searchForm.querySelector('[type="submit"]');button.disabled=true;resultList.replaceChildren();updateStatus('Searching addresses…');
   try{
     const results=await search(text,town);if(closed)return;
     if(!results.length){updateStatus('No addresses found. Include the town or postcode, or place a pin manually.');return}
     for(const r of results){
       const item=document.createElement('button');item.type='button';item.className='map-result';
       const title=document.createElement('strong');title.textContent=r.label;
       const detail=document.createElement('span');detail.className='small muted';
       detail.textContent=(!['building','amenity','house'].includes(r.type)||r.confidence!==null&&r.confidence<.8)?'Approximate search result — verify on the map':'Select and verify exact access point';
       item.append(title,detail);
       item.addEventListener('click',()=>{select(r.latitude,r.longitude,{address:r.label});resultList.replaceChildren();updateStatus('Address selected. Drag the pin to the exact checkpoint.');});
       resultList.append(item);
     }
     updateStatus('Choose the correct result, then verify the pin.');
   }catch(e){updateStatus(e.message||'Address search failed.',true)}finally{searching=false;button.disabled=false}
 });
 dialog.showModal();syncPreview();
 ensureLeaflet().then(leaflet=>{
   if(closed)return;L=leaflet;
   map=L.map($('.checkpoint-map'),{scrollWheelZoom:true,maxBounds:[[-85.05,-180],[85.05,180]],maxBoundsViscosity:1}).setView(viewport.center,viewport.zoom);
   const tiles=L.tileLayer(TILE_URL,{maxZoom:19,noWrap:true,attribution:'© <a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener">OpenStreetMap contributors</a>'}).addTo(map);
   let errors=0;tiles.on('tileerror',()=>{if(++errors===3)updateStatus('Some map tiles could not load. Coordinates and address search still work.',true)});
   map.on('click',e=>select(e.latlng.lat,e.latlng.lng,{preserveView:true,source:'map'}));
   syncPreview({pan:!!selected});map.invalidateSize();
   if(!search)updateStatus('Map and GPS are ready. Address search requires organiser sign-in.');
   else updateStatus('Map ready. Search, tap the map or drag the pin.');
 }).catch(e=>{updateStatus(e.message,true);$('.checkpoint-map').classList.add('map-unavailable')});
}
