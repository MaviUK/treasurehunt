const install=document.querySelector('#install-app');
const guide=document.querySelector('#install-guide');
let pending=null;
const standalone=matchMedia('(display-mode: standalone)').matches||navigator.standalone===true;
if(standalone){install?.classList.add('hidden');}
else if(install){
 install.classList.remove('hidden');
 window.addEventListener('beforeinstallprompt',e=>{e.preventDefault();pending=e;install.textContent='Install app'});
 window.addEventListener('appinstalled',()=>{pending=null;guide.hidden=true;install.classList.add('hidden')});
 install.addEventListener('click',async()=>{
   if(pending){const prompt=pending;pending=null;try{await prompt.prompt();await prompt.userChoice}catch{/* browser can still use manual install */}install.textContent='Add to home screen';return}
   guide.hidden=!guide.hidden;install.setAttribute('aria-expanded',String(!guide.hidden));
 });
}
if('serviceWorker' in navigator&&window.isSecureContext){navigator.serviceWorker.register('/sw.js',{scope:'/'}).catch(()=>{/* normal browser Player HQ remains available */})}
