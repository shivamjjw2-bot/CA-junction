import {AI_BASE} from '../_lib/ai-router.js';
const KEY='sb_publishable_kQX9-4ob68XddAoymggAaA_Tlx-r7yg';
export async function onRequestGet({request,env}){
 try{
  const authorization=request.headers.get('authorization');
  if(!authorization?.startsWith('Bearer '))return Response.json({error:'Sign in as the owner.'},{status:401});
  const access=await fetch(AI_BASE+'/rest/v1/rpc/is_platform_owner',{method:'POST',headers:{apikey:KEY,authorization,'content-type':'application/json'},body:'{}',signal:AbortSignal.timeout(10000)});
  if(!access.ok||await access.json()!==true)return Response.json({error:'Owner access required.'},{status:403});
  if(!env.GEMINI_API_KEY)return Response.json({error:'Provider credential is not configured.'},{status:503});
  const models=[];let page='';
  for(let n=0;n<5;n++){
   const r=await fetch('https://generativelanguage.googleapis.com/v1beta/models?pageSize=100'+(page?'&pageToken='+encodeURIComponent(page):''),{headers:{'x-goog-api-key':env.GEMINI_API_KEY},signal:AbortSignal.timeout(15000)});
   if(!r.ok)return Response.json({error:'Model availability could not be verified.',status:r.status},{status:503});
   const data=await r.json();models.push(...(data.models||[]).filter(m=>m.supportedGenerationMethods?.includes('generateContent')).map(m=>({id:m.name.replace(/^models\//,''),input_limit:m.inputTokenLimit,output_limit:m.outputTokenLimit,methods:m.supportedGenerationMethods})));
   page=data.nextPageToken;if(!page)break;
  }
  return Response.json({models,complete:!page,note:'Availability does not verify free eligibility or project quotas. No model has been enabled.'},{headers:{'cache-control':'no-store'}});
 }catch{return Response.json({error:'Availability check is temporarily unavailable.'},{status:503})}
}
