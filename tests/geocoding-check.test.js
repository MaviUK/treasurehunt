import {test} from 'node:test';
import assert from 'node:assert/strict';
import {verifyGeocoding} from '../scripts/geocoding-check.mjs';
test('real-provider check skips missing keys without contacting the network',async()=>{
 assert.equal(await verifyGeocoding('',()=>{throw Error('unexpected fetch')}),'not-configured');
});
test('valid provider response produces a key-free status',async()=>{
 assert.equal(await verifyGeocoding('fake-key',async url=>{
   const q=new URL(url);
   assert.equal(q.hostname,'api.geoapify.com');
   assert.equal(q.searchParams.get('apiKey'),'fake-key');
   assert.match(q.searchParams.get('text'),/Bangor Castle/);
   return Response.json({results:[{formatted:'Public landmark',lat:54.66,lon:-5.67}]});
 }),'verified');
});
test('invalid results, rejected keys, rate limits and network failures stay safe',async()=>{
 assert.equal(await verifyGeocoding('fake-key',async()=>Response.json({results:[{formatted:'Invalid',lat:999,lon:0}]})),'no-valid-result');
 assert.equal(await verifyGeocoding('fake-key',async()=>new Response('secret in upstream response',{status:403})),'credential-rejected');
 assert.equal(await verifyGeocoding('fake-key',async()=>new Response('',{status:429})),'rate-limited');
 assert.equal(await verifyGeocoding('fake-key',async()=>{throw Error('secret in error')}),'upstream-unavailable');
});
