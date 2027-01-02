// 96 random bits, unique per event challenge. Whitespace, case and printed
// grouping hyphens are ignored when a player transcribes a marker.
export function newMarkerCode(){
 const bytes=crypto.getRandomValues(new Uint8Array(12));
 return 'HL-'+Array.from(bytes,b=>b.toString(16).padStart(2,'0')).join('').toUpperCase();
}
export const validMarkerCode=code=>/^HL-[0-9A-F]{24}$/.test(String(code??''));
export function normalizeMarkerCode(value){
 const text=String(value??'').trim().toUpperCase().replace(/[\s-]+/g,'');
 return /^HL[0-9A-F]{24}$/.test(text)?'HL-'+text.slice(2):null;
}
export function displayMarkerCode(code){
 if(!validMarkerCode(code))throw Error('Generate a valid marker first.');
 return 'HL-'+code.slice(3).match(/.{4}/g).join(' ');
}
