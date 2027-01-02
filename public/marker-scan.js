import {normalizeMarkerCode} from './marker-code.js';
// No uploaded images. Browser-native detection when supported; manual code always works.
export async function openMarkerScanner({isCurrent,onResult}){
 if(!globalThis.BarcodeDetector||!navigator.mediaDevices?.getUserMedia||!window.isSecureContext)throw Error('Camera scanning is unavailable here. Use the printed code.');
 if(document.querySelector('#marker-scanner'))return;
 const formats=await BarcodeDetector.getSupportedFormats();
 if(!formats.includes('qr_code'))throw Error('QR scanning is unavailable here. Use the printed code.');
 if(!isCurrent())throw Error('The challenge changed. Refresh and try again.');
 const detector=new BarcodeDetector({formats:['qr_code']});
 const dialog=document.createElement('dialog');dialog.id='marker-scanner';dialog.className='scanner-dialog';
 dialog.innerHTML='<div class="edit-head"><h2>Scan checkpoint marker</h2><button type="button" class="btn secondary small-btn">Cancel</button></div><video playsinline muted autoplay aria-label="Rear camera preview"></video><p role="status">Allow camera access and aim at the HuntLocal QR. No photos are uploaded.</p>';
 const video=dialog.querySelector('video'),status=dialog.querySelector('[role="status"]');let stream=null,stopped=false,delay=null,deadline=null;
 const cleanup=()=>{
   if(stopped)return;stopped=true;clearTimeout(delay);clearTimeout(deadline);stream?.getTracks().forEach(t=>t.stop());video.srcObject=null;
   document.removeEventListener('visibilitychange',visibility);window.removeEventListener('pagehide',cleanup);window.removeEventListener('offline',cleanup);
   if(dialog.open)dialog.close();dialog.remove();
 };
 const visibility=()=>{if(document.hidden)cleanup()};
 dialog.querySelector('button').onclick=cleanup;
 dialog.addEventListener('close',cleanup,{once:true});
 document.addEventListener('visibilitychange',visibility);window.addEventListener('pagehide',cleanup);window.addEventListener('offline',cleanup);
 document.body.append(dialog);dialog.showModal();
 deadline=setTimeout(cleanup,60000);
 const scan=async()=>{
   if(stopped)return;
   if(!isCurrent()){cleanup();return}
   try{
     if(video.readyState>=2){
       const results=await detector.detect(video);
       if(stopped||!isCurrent()){cleanup();return}
       for(const item of results){const code=normalizeMarkerCode(item.rawValue);if(code){cleanup();onResult(code);return}}
       if(results.length)status.textContent='This is not a HuntLocal marker. Aim at the printed HuntLocal QR.';
     }
   }catch{status.textContent='Unable to read a code. Use the printed code instead.';stream?.getTracks().forEach(t=>t.stop());return}
   if(!stopped)delay=setTimeout(scan,250);
 };
 try{
   stream=await navigator.mediaDevices.getUserMedia({video:{facingMode:{ideal:'environment'}},audio:false});
   if(stopped||!isCurrent()){stream.getTracks().forEach(t=>t.stop());cleanup();return}
   video.srcObject=stream;await video.play();if(!stopped)scan();
 }catch{cleanup();throw Error('Could not open the camera. Enter the printed code instead.')}
}
