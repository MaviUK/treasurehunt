import test from 'node:test';
import assert from 'node:assert/strict';
import {initialAllocation,capacityForecast} from '../public/capacity.js';
const points=capacities=>capacities.map((capacity,i)=>({name:'Point '+(i+1),capacity}));
test('100 teams and 10 equal locations gets exactly 10 each',()=>{
 const forecast=initialAllocation(points(Array(10).fill(10)),100);
 assert.deepEqual(forecast.rows.map(p=>p.assigned),Array(10).fill(10));
 assert.equal(forecast.excess,0);
});
test('unequal safe capacities allocate proportionately before any oversubscription',()=>{
 const p=points([1,3,8]);
 assert.deepEqual(initialAllocation(p,12).rows.map(x=>x.assigned),[1,3,8]);
 assert.deepEqual(initialAllocation(p,15).rows.map(x=>x.assigned),[1,4,10]);
 for(let n=0;n<=12;n++){
  const x=initialAllocation(p,n);assert(x.rows.every(r=>r.assigned<=r.capacity));assert.equal(x.rows.reduce((t,r)=>t+r.assigned,0),n);
 }
});
test('large event forecast stays bounded and rejects malformed drafts',()=>{
 const f=initialAllocation(points(Array(100).fill(10)),1000);
 assert.equal(f.total,1000);assert.deepEqual(f.rows.map(r=>r.assigned),Array(100).fill(10));
 assert.equal(initialAllocation(points([0]),100),null);assert.equal(initialAllocation(points([1,NaN]),100),null);
 assert.equal(initialAllocation(points([10]),1001),null);assert.equal(initialAllocation([],100),null);
});
test('renders capacity pressure and escaped location names, with actual locked count',()=>{
 const html=capacityForecast([{name:'<unsafe>',capacity:1},{name:'Second',capacity:2}],5,2);
 assert.match(html,/2 teams would exceed/);assert.match(html,/Currently locked: 2 teams/);assert.match(html,/&lt;unsafe&gt;/);assert(!html.includes('<unsafe>'));
});
