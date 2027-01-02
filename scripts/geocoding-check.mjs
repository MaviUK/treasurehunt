// Production build smoke test. One public landmark query only; no player data.
import {writeFile} from 'node:fs/promises';
import {pathToFileURL} from 'node:url';
export async function verifyGeocoding(key,fetcher=fetch){
 if(!key)return 'not-configured';
 try{
   const params=new URLSearchParams({text:'Bangor Castle, Bangor, Northern Ireland',format:'json',limit:'1',lang:'en',bias:'proximity:-5.668005,54.660845',apiKey:key});
   const res=await fetcher('https://api.geoapify.com/v1/geocode/search?'+params,{signal:AbortSignal.timeout(12000)});
   if(!res.ok)return res.status===401||res.status===403?'credential-rejected':res.status===429?'rate-limited':'upstream-unavailable';
   const data=await res.json();
   return Array.isArray(data.results)&&data.results.some(r=>typeof r.lat==='number'&&typeof r.lon==='number'&&Number.isFinite(r.lat)&&Number.isFinite(r.lon)&&Math.abs(r.lat)<=90&&Math.abs(r.lon)<=180&&typeof r.formatted==='string'&&r.formatted.trim())?'verified':'no-valid-result';
 }catch{return 'upstream-unavailable'}
}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){
 const status=await verifyGeocoding(process.env.GEOAPIFY_API_KEY);
 // Deliberately publish only status and timestamp, never API credentials, raw results,
 // request URLs, headers, or response bodies. This check does not gate map availability.
 await writeFile(new URL('../public/geocoding-status.json',import.meta.url),JSON.stringify({provider:'Geoapify',status,checkedAt:new Date().toISOString(),check:'public-landmark-forward-geocoding'})+'\n');
 console.log('Geoapify build-time connection check: '+status);
}
