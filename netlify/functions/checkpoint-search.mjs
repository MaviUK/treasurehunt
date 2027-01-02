import {SUPABASE_URL,PUBLISHABLE_KEY} from '../../public/config.js';

// Only signed-in organisers can spend Geoapify credits. No service role key is needed.
const response=(data,status=200)=>Response.json(data,{status,headers:{'Cache-Control':'no-store','X-Content-Type-Options':'nosniff'}});
const fail=(error,status)=>response({error},status);
export const config={
  path:'/api/checkpoint-search',
  rateLimit:{windowSize:60,windowLimit:15,aggregateBy:['ip','domain']}
};
export default async function handler(request){
  if(request.method!=='POST')return fail('Search requires POST.',405);
  const authorization=request.headers.get('authorization')||'';
  if(!/^Bearer [A-Za-z0-9._-]{16,4096}$/.test(authorization))return fail('Sign in as an organiser to search.',401);
  let body;
  try{
    const raw=await request.text();
    if(raw.length>2000)return fail('Search is too long.',400);
    body=JSON.parse(raw);
  }catch{return fail('Enter a public address, postcode or landmark.',400)}
  const query=typeof body?.query==='string'?body.query.trim():'';
  const town=typeof body?.town==='string'?body.town.trim():'';
  if(query.length<3||query.length>200||town.length>100)return fail('Enter a search of 3–200 characters.',400);
  try{
    const auth=await fetch(SUPABASE_URL+'/rest/v1/hunt_admins?select=user_id&limit=1',{
      headers:{apikey:PUBLISHABLE_KEY,Authorization:authorization},signal:AbortSignal.timeout(8000)
    });
    if(auth.status===401)return fail('Session expired. Sign in again.',401);
    if(auth.status===403)return fail('Organiser access is required.',403);
    if(!auth.ok)return fail('Could not verify organiser access. Try again.',503);
    const rows=await auth.json();
    if(!Array.isArray(rows)||!rows.length||!rows[0]?.user_id)return fail('Organiser access is required.',403);
    const apiKey=typeof Netlify!=='undefined'?Netlify.env.get('GEOAPIFY_API_KEY'):process.env.GEOAPIFY_API_KEY;
    if(!apiKey)return fail('Address search is not configured yet. Add GEOAPIFY_API_KEY to Netlify Functions, or select a pin manually.',503);
    const params=new URLSearchParams({text:query,format:'json',limit:'6',lang:'en',apiKey});
    // Only a coarse town bias, never the phone's precise position or other checkpoint data.
    const bangorNI=/^bangor(?:,?\s+(?:county down|co\.? down|northern ireland))?$/i.test(town);
    params.set('bias',bangorNI?'proximity:-5.668005,54.660845':'countrycode:gb');
    const upstream=await fetch('https://api.geoapify.com/v1/geocode/search?'+params,{signal:AbortSignal.timeout(10000)});
    if(upstream.status===429)return fail('The mapping service has reached its search limit. Try again later or use the map.',429);
    if(!upstream.ok)return fail('Address lookup is unavailable. Check the mapping configuration or pick the location on the map.',502);
    const data=await upstream.json();
    const results=(Array.isArray(data.results)?data.results:[]).slice(0,6).flatMap(r=>{
      if(typeof r.lat!=='number'||typeof r.lon!=='number'||!Number.isFinite(r.lat)||!Number.isFinite(r.lon)||Math.abs(r.lat)>90||Math.abs(r.lon)>180||typeof r.formatted!=='string'||!r.formatted.trim())return [];
      const type=typeof r.result_type==='string'?r.result_type:'';
      return [{label:r.formatted.slice(0,500),latitude:r.lat,longitude:r.lon,type,
        confidence:typeof r.rank?.confidence==='number'&&Number.isFinite(r.rank.confidence)?Math.max(0,Math.min(1,r.rank.confidence)):null}];
    });
    return response({results});
  }catch{
    // Never return upstream URLs (which contain credentials) or tokens.
    return fail('Address search timed out or is temporarily unavailable. Use the map or try again.',503);
  }
}
