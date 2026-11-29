// Server-only. No provider call is allowed without a durable reservation.
export const BUSY_MESSAGE='Our intelligent study tools are temporarily experiencing high demand. You can continue accessing existing study resources. Please try generating new content later.';
export const AI_BASE='https://acfwnunfglnjnxoxhxfd.supabase.co';
const KEY='sb_publishable_kQX9-4ob68XddAoymggAaA_Tlx-r7yg';
const PROVIDER='https://generativelanguage.googleapis.com/v1beta/models/';
export function unavailable(status=503){return Response.json({error:BUSY_MESSAGE,code:status===429?'QUOTA':'AI_UNAVAILABLE'},{status,headers:{'cache-control':'no-store','retry-after':'60'}})}
export async function control(env,action,payload={},fetcher=globalThis.fetch){
 if(!env.CA_AI_DATABASE_SECRET)throw Error('AI_CONTROL_NOT_CONFIGURED');
 const headers={apikey:env.CA_AI_DATABASE_SECRET,'content-type':'application/json'};
 if(!env.CA_AI_DATABASE_SECRET.startsWith('sb_secret_'))headers.authorization='Bearer '+env.CA_AI_DATABASE_SECRET;
 const r=await fetcher(AI_BASE+'/rest/v1/rpc/ca_ai_control',{method:'POST',headers,body:JSON.stringify({p_action:action,p_payload:payload}),signal:AbortSignal.timeout(10000)});
 if(!r.ok)throw Error('AI_CONTROL_UNAVAILABLE');
 return r.json();
}
export function createAiGateway({env,token,feature,fetcher=globalThis.fetch}){
 let attempts=0,identity;
 const rpc=(action,payload)=>control(env,action,payload,fetcher);
 async function user(){
  if(!identity)identity=(async()=>{const r=await fetcher(AI_BASE+'/auth/v1/user',{headers:{apikey:KEY,authorization:'Bearer '+String(token||'').replace(/^Bearer\s+/i,'')},signal:AbortSignal.timeout(10000)});if(!r.ok)throw Error('AUTH_REQUIRED');const u=await r.json();if(!u.id)throw Error('AUTH_REQUIRED');return u.id})();
  return identity;
 }
 async function generate(url,init={}){
  let reservation,start=Date.now();
  try{
   init.signal?.throwIfAborted();
   const u=new URL(url),match=u.pathname.match(/^\/v1beta\/models\/([a-zA-Z0-9.-]+):generateContent$/);
   if(u.origin!=='https://generativelanguage.googleapis.com'||!match||u.search||init.method!=='POST')return unavailable();
   if(attempts>=3||!env.GEMINI_API_KEY)return unavailable(429);
   const userId=await user(),config=await rpc('config',{});
   if(!config.enabled)return unavailable();
   const body=JSON.parse(init.body),hasPdf=/file_data|fileData|application\/pdf/.test(JSON.stringify(body.contents));
   // No tools with separate billing, implicit paid fallback, or provider-side caches.
   if(body.tools||body.cachedContent)return unavailable();
   const candidates=(config.models||[]).filter(m=>/^[a-zA-Z0-9.-]+$/.test(m.id)&&m.enabled&&m.free_verified&&m.features.includes(feature)&&(!hasPdf||m.pdf));
   let limited=false;
   for(const model of candidates.sort((a,b)=>Number(b.id===match[1])-Number(a.id===match[1]))){
   if(++attempts>3)break;
   init.signal?.throwIfAborted(); reservation=null;start=Date.now();
   const output=body.generationConfig?.maxOutputTokens;
   if(!Number.isSafeInteger(output)||output<1||output>model.output_limit)continue;
   if(!(await rpc('preflight',{model:model.id,user_id:userId})).allowed){limited=true;continue;}
   if(!model.id.startsWith('gemini-3.'))delete body.generationConfig?.thinkingConfig;
   const count=await fetcher(PROVIDER+model.id+':countTokens',{method:'POST',headers:{'content-type':'application/json','x-goog-api-key':env.GEMINI_API_KEY},body:JSON.stringify({generateContentRequest:{model:'models/'+model.id,...body}}),signal:AbortSignal.timeout(15000)});
   if(count.status===429){limited=true;continue;}
   if(!count.ok)return unavailable(count.status===429?429:503);
   const tokens=(await count.json()).totalTokens;
   if(!Number.isSafeInteger(tokens)||tokens<=0||tokens>model.input_limit)return unavailable();
   reservation=await rpc('reserve',{model:model.id,user_id:userId,feature,input_tokens:tokens});
   if(!reservation.allowed){limited ||= reservation.reason==='quota';continue;}
   const response=await fetcher(PROVIDER+model.id+':generateContent',{...init,body:JSON.stringify(body),headers:{'content-type':'application/json','x-goog-api-key':env.GEMINI_API_KEY},signal:init.signal?AbortSignal.any([init.signal,AbortSignal.timeout(90000)]):AbortSignal.timeout(90000)});
   const data=await response.json().catch(()=>null);
   const complete=response.ok&&data?.candidates?.[0]?.finishReason==='STOP';
   const retry=Math.min(3600,Math.max(60,Number(response.headers.get('retry-after'))||60));
   const daily=response.status===429&&/perday|per_day|per day/i.test(JSON.stringify(data?.error||{}));
   await rpc('finish',{id:reservation.id,status:response.status,success:complete,latency_ms:Date.now()-start,input_tokens:data?.usageMetadata?.promptTokenCount||tokens,output_tokens:data?.usageMetadata?.candidatesTokenCount||0,cooldown_seconds:retry,daily_exhausted:daily});
   if(response.status===429){limited=true;continue;}
   if(!response.ok||!data)return unavailable(response.status===429?429:503);
   return Response.json(data);
   }
   return unavailable(limited?429:503);
  }catch{
   if(reservation?.allowed)await rpc('finish',{id:reservation.id,status:503,success:false,latency_ms:Date.now()-start,cooldown_seconds:60}).catch(()=>{});
   return unavailable();
  }
 }
 return {generate,user,rpc};
}
