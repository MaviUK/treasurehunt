import {test} from 'node:test';
import assert from 'node:assert/strict';
import {controlRoom,playerStandings,elapsed,filteredTeams,demoControl,demoEvidence} from '../public/control.js';
test('elapsed display handles missing values and long events',()=>{
 assert.equal(elapsed(null),'—');assert.equal(elapsed(0),'00:00:00');assert.equal(elapsed(3661),'01:01:01');assert.equal(elapsed(90001),'25:00:01');
});
test('control room filters and demo label distinguish synthetic data',()=>{
 const d=demoControl();assert.equal(filteredTeams(d.teams,'flagged').length,1);assert.equal(filteredTeams(d.teams,'finished').length,2);
 const html=controlRoom({data:d,event:{title:'Demo',town:'Bangor'},demo:true});
 assert.match(html,/fictional practice data/);assert.match(html,/Over target/);assert.doesNotMatch(html,/data-action="monitor-stop"/);
 const evidence=demoEvidence(d.teams[1]);
 assert.match(controlRoom({data:d,event:{title:'Demo'},demo:true,evidence}),/Travel flag/);
});
test('organiser menu prevents premature publication and displays locked state',()=>{
 const d=demoControl();d.status='closed';d.closed_at='2027-01-09T11:00:00Z';
 const html=controlRoom({data:d,event:{title:'Demo'}});
 assert.match(html,/data-action="monitor-publish" disabled/);assert.doesNotMatch(html,/data-action="monitor-resume"/);
 d.published_at=d.closed_at;d.status='published';
 assert.doesNotMatch(controlRoom({data:d,event:{title:'Demo'},evidence:demoEvidence(d.teams[0])}),/id="review-team-form"/);
});
test('standings escape hostile team names and show only participant-safe data',()=>{
 const result=playerStandings('event',{status:'published',total_teams:100,finished_teams:1,rows:[{name:'<img src=x onerror=alert(1)>',is_self:true,rank:1,elapsed_seconds:60,completed:3,total:3,status:'finished',assigned_point:'PRIVATE',flagged:5}]},true);
 assert.match(result,/&lt;img/);assert.doesNotMatch(result,/<img|PRIVATE/);assert.match(result,/Published practice results/);assert.match(result,/01:00/);
});
