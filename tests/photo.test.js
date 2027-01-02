import test from 'node:test';
import assert from 'node:assert/strict';
import {PHOTO_LIMIT,photoBudget,validPhotoPath,validJpeg,photoPlayerForm} from '../public/photo-evidence.js';
import {controlRoom,demoControl,demoEvidence} from '../public/control.js';
import {resultsCsv} from '../public/results-export.js';

test('photo budget counts all photo challenges per locked team and validates exact object paths',()=>{
 const p=[{challenges:[{type:'photo'},{type:'qr'},{type:'photo'}]},{challenges:[{type:'text'},{type:'photo'}]}];
 assert.equal(photoBudget(p,100),300);
 assert.equal(photoBudget(p,0),0);
 assert.equal(photoBudget(p,-1),0);
 const path='aabbccdd-0000-1111-2222-333344445555/12345678-1234-1234-1234-123456789abc.jpg';
 assert(validPhotoPath(path));assert(!validPhotoPath('../'+path));assert(!validPhotoPath(path+'?token=anything'));
});
test('photo validation bounds size and rejects wrong content type or missing JPEG markers',async()=>{
 const bytes=Uint8Array.from([255,216,255,0,255,217]);
 assert(await validJpeg(new Blob([bytes],{type:'image/jpeg'})));
 assert(!await validJpeg(new Blob([bytes],{type:'image/png'})));
 assert(!await validJpeg(new Blob([Uint8Array.from([1,2,3,4])],{type:'image/jpeg'})));
 assert(!await validJpeg(new Blob([new Uint8Array(PHOTO_LIMIT+1)],{type:'image/jpeg'})));
});
test('players explicitly submit a local photo preview; no automatic upload or text answer',()=>{
 const opts={event:'<script>',visit:'visit',index:0};
 let html=photoPlayerForm(opts);
 assert.match(html,/capture="environment"/);assert.match(html,/data-action="photo-submit"[^>]+disabled/);assert.doesNotMatch(html,/<script>/);assert.doesNotMatch(html,/name="answer"/);
 html=photoPlayerForm({...opts,draft:{url:'blob:preview',blob:{size:2000}}});
 assert.match(html,/src="blob:preview"/);assert.doesNotMatch(html,/data-action="photo-submit"[^>]+disabled/);assert.match(html,/Do not include people/);
});
test('organiser photo review only after close, export and cleanup only after publication',()=>{
 const data=demoControl(),evidence=demoEvidence(data.teams[0]);
 evidence.visits[0].photos=[{photo_id:'test',challenge_index:0,prompt:'<script>',instructions:'Landmark',nickname:'A',byte_size:1000,decision:'needs_review',path:'private/path',duplicate_indicator:true,reviews:[]}];
 data.submitted_photos=1;data.photo_files=1;
 let html=controlRoom({data,event:{title:'Demo'},evidence});
 assert.match(html,/View private photo/);assert.match(html,/Matching file indicator/);assert.doesNotMatch(html,/private\/path|<script>|photo-review-form|monitor-export|monitor-photo-remove/);
 data.closed_at='2027-01-09T11:00:00Z';
 html=controlRoom({data,event:{title:'Demo'},evidence});
 assert.match(html,/photo-review-form/);assert.match(html,/monitor-publish" disabled/);assert.doesNotMatch(html,/monitor-export/);
 data.published_at=data.closed_at;
 html=controlRoom({data,event:{title:'Demo'},evidence});
 assert.doesNotMatch(html,/photo-review-form/);assert.match(html,/monitor-export/);assert.match(html,/monitor-photo-remove/);
});
test('CSV export requires published results and neutralizes spreadsheet formulas',()=>{
 const event={title:'=1+1',town:'Bangor',event_date:'2027-01-09'},data={teams:[{name:'  @SUM(1)',rank:1,completed:3,total:3,finished_at:'2027-01-09T10:34:12Z',elapsed_seconds:2052,decision:'cleared',private_gps:'NO_EXPORT'},{name:'A "team"',completed:0,total:3,decision:'excluded'}]};
 assert.throws(()=>resultsCsv(event,data),/Publish/);
 const csv=resultsCsv(event,{...data,published_at:'2027-01-09T12:00:00Z'});
 assert.match(csv,/"'=1\+1"/);assert.match(csv,/"'  @SUM\(1\)"/);assert.match(csv,/"A ""team"""/);assert.match(csv,/"Excluded"/);assert.doesNotMatch(csv,/NO_EXPORT/);
});
