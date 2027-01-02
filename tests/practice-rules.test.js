import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {STANDARD_PRACTICE_RULES,rulesPreview,rulesDetails,rulesAcknowledgement,preflightForm} from '../public/practice-rules.js';
test('standard rules preview matches the authoritative migration',()=>{
 const sql=fs.readFileSync(new URL('../supabase/migrations/20270102110506_hunt_practice_rules_and_preflight.sql',import.meta.url),'utf8');
 assert.equal(sql.split('$text$')[1],STANDARD_PRACTICE_RULES);
 assert.equal(rulesPreview('  '),STANDARD_PRACTICE_RULES);
 assert.match(rulesPreview('Meet the organiser.'),/Event-specific instructions:\nMeet the organiser\./);
});
test('rules display escapes administrator input and requires an individual opt-in',()=>{
 const l={requires_rules_ack:true,rules_text:'<script>alert(1)</script>\nKeep together.'};
 assert.equal(rulesDetails({requires_rules_ack:false,rules_text:'old'}),'');
 const html=rulesAcknowledgement(l);
 assert(!html.includes('<script>'));assert.match(html,/&lt;script&gt;/);
 assert.match(html,/type="checkbox" name="rules_ack" value="yes" required/);
 assert.doesNotMatch(html,/<input[^>]*\schecked(?:\s|>)/);
 assert.match(html,/<details class="rules-details" open>/);
});
test('preflight requires all three confirmations and supports an unavailable start',()=>{
 const form=preflightForm(true);
 for(const name of ['safe_route','markers','briefed'])assert.match(form,new RegExp('name="'+name+'" value="yes" required'));
 assert.match(form,/disabled>Start practice hunt/);
 assert.doesNotMatch(form,/<input[^>]*\schecked(?:\s|>)/);
 assert.doesNotMatch(preflightForm(false),/disabled>Start/);
});
