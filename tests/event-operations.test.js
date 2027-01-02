import test from 'node:test';
import assert from 'node:assert/strict';
import {scheduleEditor,scheduleDetails,deadlinePassed,awaitingScheduledStart,playerAnnouncements,announcementPanel} from '../public/event-operations.js';
import {controlRoom,demoControl} from '../public/control.js';
const lobby={registration_closes_at:'2027-07-03T08:30:00Z',scheduled_start_at:'2027-07-03T09:00:00Z'};
test('optional scheduled gate uses UTC timestamps and UK summer time for display',()=>{
 assert(!deadlinePassed(null));assert(!awaitingScheduledStart({}));
 assert(!deadlinePassed(lobby,Date.parse('2027-07-03T08:29:59Z')));
 assert(deadlinePassed(lobby,Date.parse('2027-07-03T08:30:00Z')));
 assert(awaitingScheduledStart(lobby,Date.parse('2027-07-03T08:59:59Z')));
 assert(!awaitingScheduledStart(lobby,Date.parse('2027-07-03T09:00:00Z')));
 const html=scheduleDetails(lobby,{now:Date.parse('2027-07-03T08:00:00Z')});
 assert.match(html,/09:30/);assert.match(html,/10:00/);assert.match(html,/organiser release/);
 assert.match(scheduleDetails({}),/Manual practice/);
});
test('organiser schedule selection is optional and locked after registration',()=>{
 assert.match(scheduleEditor({}),/value="" selected/);
 const html=scheduleEditor({registration_cutoff_minutes:30},true);
 assert.match(html,/data-field="registration_cutoff_minutes" disabled/);assert.match(html,/value="30" selected/);
});
test('only current connected unacknowledged players see receipt control and untrusted message content is escaped',()=>{
 const t={event_id:'E',announcements:[{id:'M',kind:'safety',message:'<script>bad</script>',sent_at:'2027-01-02T11:00:00Z',acknowledged:false}]};
 const html=playerAnnouncements(t,true);
 assert.match(html,/role="alert"/);assert.match(html,/data-action="ack-announcement"/);assert.match(html,/&lt;script&gt;/);assert.doesNotMatch(html,/<script>/);
 assert.doesNotMatch(playerAnnouncements(t,false),/data-action="ack-announcement"/);
 t.announcements[0].acknowledged=true;assert.doesNotMatch(playerAnnouncements(t,true),/data-action="ack-announcement"/);
});
test('announcements available in live control room; only running hunt allows atomic safety alert and published lock prevents send',()=>{
 assert.doesNotMatch(announcementPanel({active:false}),/value="safety"/);
 assert.match(announcementPanel({active:true}),/value="safety"/);
 assert.doesNotMatch(announcementPanel({active:true,published:true}),/announcement-form/);
 assert.doesNotMatch(announcementPanel({active:true,demo:true}),/announcement-form/);
 const d=demoControl();d.announcements=[{kind:'update',message:'Example',id:'1',acknowledged:1,members:2,sent_at:'2027-01-02T11:00:00Z'}];
 const html=controlRoom({data:d,event:{id:'event',title:'Demo'}});
 assert.match(html,/data-event="event"/);assert.match(html,/1 \/ 2 members acknowledged/);
});
