import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import {stateIsFresh,MAX_STATE_AGE_MS} from '../public/connection.js';
const get=path=>fs.readFileSync(new URL('../'+path,import.meta.url));
test('only recent server state with available connectivity is fresh',()=>{
 const now=100000;
 assert(stateIsFresh(now,true,now));
 assert(stateIsFresh(now-MAX_STATE_AGE_MS+1,true,now));
 assert(!stateIsFresh(now-MAX_STATE_AGE_MS,true,now));
 assert(!stateIsFresh(now,false,now));
 assert(!stateIsFresh(0,true,now));
 assert(!stateIsFresh(now+1,true,now));
 assert(!stateIsFresh(NaN,true,now));
});
test('install manifest has real correctly sized icons and player start URL',()=>{
 const manifest=JSON.parse(get('public/manifest.webmanifest'));
 assert.equal(manifest.start_url,'/play');assert.equal(manifest.display,'standalone');
 assert.equal(manifest.icons.length,2);
 for(const icon of manifest.icons){
   const png=get('public'+icon.src),[w,h]=icon.sizes.split('x').map(Number);
   assert.equal(png.subarray(1,4).toString(),'PNG');assert.equal(png.readUInt32BE(16),w);assert.equal(png.readUInt32BE(20),h);
 }
 assert.match(get('public/play.html').toString(),/rel="manifest"/);
});
test('worker intercepts only player navigation and supplies generic offline message',async()=>{
 const handlers={}, cached=new Response('Generic offline message');let requests=0,cacheReads=0,failed=true,installPath;
 const context={URL,Request,Response,self:{location:{origin:'https://hunt.test'},addEventListener:(n,f)=>handlers[n]=f,skipWaiting:()=>{},clients:{claim:()=>{}}},
   fetch:async(request,opts)=>{requests++;assert.equal(opts.cache,'no-store');if(failed)throw Error('offline');return new Response('fresh player')},
   caches:{match:async(path)=>{cacheReads++;assert.equal(path,'/offline.html');return cached.clone()},open:async()=>({add:async req=>{installPath=req.url}}),keys:async()=>[],delete:async()=>true}};
 // Node Request needs an absolute URL; worker resolves against its origin.
 context.Request=function(path,opts){return new Request(new URL(path,context.self.location.origin),opts)};
 vm.runInNewContext(get('public/sw.js').toString(),context);
 let installation;handlers.install({waitUntil:p=>installation=p});await installation;
 assert.equal(installPath,'https://hunt.test/offline.html');
 const call=(url,method='GET',mode='navigate')=>{let promise;handlers.fetch({request:{url,method,mode},respondWith:p=>promise=p});return promise};
 assert.equal(call('https://hunt.test/api/checkpoint-search','POST'),undefined);
 assert.equal(call('https://hunt.test/play.js','GET','cors'),undefined);
 assert.equal(call('https://supabase.test/rest/v1/rpc/hunt_my_game','POST','cors'),undefined);
 assert.equal(call('https://hunt.test/','GET','navigate'),undefined);
 assert.equal(requests,0);
 assert.equal(await (await call('https://hunt.test/play')).text(),'Generic offline message');
 assert.equal(cacheReads,1);
 failed=false;
 assert.equal(await (await call('https://hunt.test/play.html')).text(),'fresh player');
 assert.equal(cacheReads,1);
});
