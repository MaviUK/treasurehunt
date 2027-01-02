// The browser's "online" bit is only a hint. Only a recent successful server
// refresh proves that the clue and organiser safety state are current.
export const MAX_STATE_AGE_MS=15000;
export function stateIsFresh(lastSuccess,online,now=Date.now()){
 return online!==false&&Number.isFinite(lastSuccess)&&lastSuccess>0&&now>=lastSuccess&&now-lastSuccess<MAX_STATE_AGE_MS;
}
