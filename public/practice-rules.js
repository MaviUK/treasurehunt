export const STANDARD_PRACTICE_RULES="This is a free practice hunt. No cash prizes or entry fees.\nStay together as a team and walk between checkpoints. Stop safely before using your phone. Follow road rules, respect other people and never enter unsafe or restricted areas.\nUse your own signed-in phone. Every team member must check in personally. Do not fake GPS readings, share marker codes or answers with other teams, or interfere with checkpoints.\nIf the hunt pauses, ends, your connection is lost, or a location is unsafe, stop travelling and follow organiser instructions. Safety comes before finish times. You may stop participating at any time.\nFinish times and checkpoint evidence are recorded by the server. Standings are provisional until the organiser reviews and publishes practice results. GPS readings, marker verification and suspicious activity flags are not conclusive proof of cheating.";
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
export const rulesPreview=additional=>STANDARD_PRACTICE_RULES+(String(additional??'').trim()?'\n\nEvent-specific instructions:\n'+String(additional).trim():'');
export function rulesDetails(lobby,{expanded=false}={}){
 if(!lobby?.requires_rules_ack||!lobby.rules_text)return '';
 return '<details class="rules-details" '+(expanded?'open':'')+'><summary>Practice rules &amp; safety</summary><div class="rules-text">'+esc(lobby.rules_text)+'</div></details>';
}
export function rulesAcknowledgement(lobby){
 if(!lobby?.requires_rules_ack)return '';
 return '<section class="rules-ack">'+rulesDetails(lobby,{expanded:true})+'<label class="check-label"><input type="checkbox" name="rules_ack" value="yes" required> I have read the practice rules and will follow them on my own phone.</label></section>';
}
export function preflightForm(disabled=false){
 return '<form class="form preflight-form" id="practice-start-form"><label class="check-label"><input type="checkbox" name="safe_route" value="yes" required> I have checked each real location and the walking routes for safe, lawful access, including capacity and road crossings.</label><label class="check-label"><input type="checkbox" name="markers" value="yes" required> Any QR markers have permission, the correct printed codes and safe placement (or none are used).</label><label class="check-label"><input type="checkbox" name="briefed" value="yes" required> Players know how to stop safely, follow organiser instructions and report an issue. No cash prizes.</label><button class="btn primary" '+(disabled?'disabled':'')+'>Start practice hunt</button></form>';
}
