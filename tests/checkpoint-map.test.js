import {test} from 'node:test';
import assert from 'node:assert/strict';
import {coordinates,validRadius,initialViewport} from '../public/checkpoint-map.js';
import handler from '../netlify/functions/checkpoint-search.mjs';
const bearer='Bearer test-token-with-sufficient-length-000';
const key='unit-test-geoapify-key-NOTREAL';
const request=(body,{method='POST',token=bearer}={})=>new Request('https://example.invalid/api/checkpoint-search',{method,headers:{authorization:token,'Content-Type':'application/json'},...(method==='POST'?{body:JSON.stringify(body)}:{})});
const auth=()=>Response.json([{user_id:'mock-admin'}]);
async function mocked(fn,run,{withKey=true}={}){
 const oldFetch=globalThis.fetch,oldKey=process.env.GEOAPIFY_API_KEY;
 globalThis.fetch=fn;
 if(withKey)process.env.GEOAPIFY_API_KEY=key;else delete process.env.GEOAPIFY_API_KEY;
 try{return await run()}finally{
   globalThis.fetch=oldFetch;
   if(oldKey===undefined)delete process.env.GEOAPIFY_API_KEY;else process.env.GEOAPIFY_API_KEY=oldKey;
 }
}
test('coordinates distinguish unset from valid zero coordinates and reject malformed values',()=>{
 assert.deepEqual(coordinates('0','0'),{latitude:0,longitude:0});
 for(const vals of [['',0],[null,0],['  ',0],[91,-5],[45,181],[NaN,1],[{},0],[true,0]])assert.equal(coordinates(...vals),null);
 assert.deepEqual(coordinates('54.66','-5.67'),{latitude:54.66,longitude:-5.67});
});
test('radius limited to integer 10–200m; viewport does not save an implied checkpoint',()=>{
 assert.equal(validRadius('10'),10);assert.equal(validRadius(200),200);
 for(const r of [9,201,12.5,'',null,NaN])assert.equal(validRadius(r),null);
 assert.deepEqual(initialViewport({latitude:'',longitude:''},'Bangor').center,[54.660845,-5.668005]);
 assert.equal(initialViewport({latitude:'',longitude:''},'Bangor, Wales').zoom,6);
 assert.deepEqual(initialViewport({latitude:0,longitude:0},'Bangor'),{center:[0,0],zoom:17});
});
test('anonymous, invalid, and not-POST requests never contact either service',async()=>{
 await mocked(()=>{throw Error('unexpected fetch')},async()=>{
   assert.equal((await handler(request({query:'Bangor Castle'},{token:''}))).status,401);
   assert.equal((await handler(request({},{}))).status,400);
   assert.equal((await handler(request({}, {method:'GET'}))).status,405);
 });
});
test('ordinary authenticated players cannot spend geocoding credits',async()=>{
 let calls=0;
 await mocked(async()=>{calls++;return Response.json([])},async()=>{
   const r=await handler(request({query:'Bangor Castle',town:'Bangor'}));assert.equal(r.status,403);
   assert.equal(calls,1);
 });
});
test('not configured returns usable message after admin verification',async()=>{
 let calls=0;
 await mocked(async()=>{calls++;return auth()},async()=>{
   const r=await handler(request({query:'Bangor Castle',town:'Bangor'}));assert.equal(r.status,503);
   assert.match((await r.json()).error,/GEOAPIFY_API_KEY/);
   assert.equal(calls,1);
 },{withKey:false});
});
test('admin searches Geoapify with coarse Bangor bias; only sane coordinates returned and key never exposed',async()=>{
 let calls=0;
 await mocked(async(url,opts)=>{
   calls++;
   if(calls===1){
     assert.match(url,/\/rest\/v1\/hunt_admins\?/);assert.equal(opts.headers.Authorization,bearer);return auth();
   }
   const requestUrl=new URL(url);
   assert.equal(requestUrl.hostname,'api.geoapify.com');
   assert.equal(requestUrl.searchParams.get('apiKey'),key);
   assert.equal(requestUrl.searchParams.get('text'),'Bangor Castle');
   assert.match(requestUrl.searchParams.get('bias'),/^proximity:/);
   return Response.json({results:[
     {formatted:'Fictional valid result',lat:54.66,lon:-5.67,result_type:'building',rank:{confidence:.95}},
     {formatted:'Invalid latitude',lat:999,lon:0},
     {formatted:'Missing longitude',lat:0},
     {formatted:'Invalid string coordinate',lat:'54.66',lon:-5.67}
   ]});
 },async()=>{
   const r=await handler(request({query:'Bangor Castle',town:'Bangor'}));assert.equal(r.status,200);assert.equal(calls,2);
   const body=await r.text();assert.ok(!body.includes(key));assert.deepEqual(JSON.parse(body).results,[{label:'Fictional valid result',latitude:54.66,longitude:-5.67,type:'building',confidence:.95}]);
   assert.equal(r.headers.get('cache-control'),'no-store');
 });
});
test('upstream rate limit and failure cannot leak request URL or API key',async()=>{
 for(const status of [429,500]){
   let calls=0;
   await mocked(async()=>++calls===1?auth():new Response(key,{status}),async()=>{
     const r=await handler(request({query:'Bangor Castle',town:'Bangor'}));
     assert.equal(r.status,status===429?429:502);assert.ok(!(await r.text()).includes(key));
   });
 }
});
