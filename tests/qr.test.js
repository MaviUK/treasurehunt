import test from 'node:test';
import assert from 'node:assert/strict';
import {newMarkerCode,validMarkerCode,normalizeMarkerCode,displayMarkerCode} from '../public/marker-code.js';
import {markerMatrix} from '../public/marker-print.js';
import {newCheckpoint,copyPlan,missingItems,validateDraft} from '../public/model.js';
test('markers use cryptographic random codes, and normalize printed grouping without accepting arbitrary links',()=>{
 const codes=Array.from({length:100},newMarkerCode);
 assert.equal(new Set(codes).size,100);assert(codes.every(validMarkerCode));
 for(const code of codes){assert.equal(normalizeMarkerCode(displayMarkerCode(code).toLowerCase()),code);}
 assert.equal(normalizeMarkerCode('https://hunt.test/HL-112233445566778899AABBCC'),null);
 assert.equal(normalizeMarkerCode('HL-112233445566778899AABBC'),null);
 assert.equal(normalizeMarkerCode('HL-112233445566778899AABBCC00'),null);
});
test('new event copies rotate every QR marker and preserve text answers',()=>{
 const p=newCheckpoint();p.challenges[0].type='qr';p.challenges[0].answer=newMarkerCode();
 p.challenges.push({id:crypto.randomUUID(),type:'text',prompt:'Colour?',answer:'Blue',instructions:''});
 const copy=copyPlan([p])[0];
 assert.notEqual(copy.challenges[0].answer,p.challenges[0].answer);
 assert(validMarkerCode(copy.challenges[0].answer));
 assert.equal(copy.challenges[1].answer,'Blue');
});
test('draft readiness rejects malformed and duplicate markers and allows photo without a private answer',()=>{
 const p=newCheckpoint();p.name='Test';p.clue='Find example';p.latitude='54.6';p.longitude='-5.6';let c=p.challenges[0];c.type='qr';c.prompt='Scan';
 const d={title:'Test',town:'Bangor',event_date:'2027-01-09',start_time:'10:00',min_players:2,max_players:4,max_teams:100,prize_pence:0,checkpoints:[p]};
 assert(missingItems(d).some(i=>i.includes('QR marker')));
 c.answer='bad';assert.match(validateDraft(d),/valid QR/);
 c.answer=newMarkerCode();assert.equal(validateDraft(d),'');assert.equal(missingItems(d).length,0);
 p.challenges.push({...c,id:crypto.randomUUID()});assert.match(validateDraft(d),/own code/);
 p.challenges.pop();c.type='photo';c.answer='';assert.equal(missingItems(d).length,0);
});
test('encoder produces deterministic square version 3 QR with three finder patterns',()=>{
 const code='HL-112233445566778899AABBCC',m=markerMatrix(code);
 assert.equal(m.length,29);assert(m.every(r=>r.length===29&&r.every(v=>typeof v==='boolean')));
 for(const [row,col] of [[0,0],[0,22],[22,0]])for(let y=0;y<7;y++)for(let x=0;x<7;x++){
   const expected=x===0||x===6||y===0||y===6||x>=2&&x<=4&&y>=2&&y<=4;assert.equal(m[row+y][col+x],expected);
 }
 assert.deepEqual(m,markerMatrix(code));assert.notDeepEqual(m,markerMatrix('HL-AABBCCDDEEFF001122334455'));
 assert.throws(()=>markerMatrix('bad'),/valid marker/);
});
