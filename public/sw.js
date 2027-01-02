// Network only for the player. Never cache gameplay, clues, answers, auth,
// API requests, or map data. A single generic offline document is cached.
const CACHE='huntlocal-offline-v1';
const OFFLINE='/offline.html';
self.addEventListener('install',event=>{
 event.waitUntil(caches.open(CACHE).then(cache=>cache.add(new Request(OFFLINE,{cache:'reload'}))).then(()=>self.skipWaiting()));
});
self.addEventListener('activate',event=>{
 event.waitUntil(caches.keys().then(keys=>Promise.all(keys.filter(key=>key.startsWith('huntlocal-offline-')&&key!==CACHE).map(key=>caches.delete(key)))).then(()=>self.clients.claim()));
});
self.addEventListener('fetch',event=>{
 const url=new URL(event.request.url);
 if(event.request.method!=='GET'||event.request.mode!=='navigate'||url.origin!==self.location.origin||!['/play','/play/','/play.html'].includes(url.pathname))return;
 event.respondWith(fetch(event.request,{cache:'no-store'}).catch(async()=>await caches.match(OFFLINE)||new Response('Connection needed. Stop and stay safe. Reconnect before continuing.',{status:503,headers:{'Content-Type':'text/plain; charset=utf-8'}})));
});
