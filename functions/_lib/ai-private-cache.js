import {createAiGateway,unavailable} from './ai-router.js';
const bytes=s=>new TextEncoder().encode(s);
const hex=b=>[...new Uint8Array(b)].map(x=>x.toString(16).padStart(2,'0')).join('');
export async function privateCache({request,env,feature,version,handler}){
 const token=request.headers.get('authorization'),ai=createAiGateway({env,token,feature});
 let lease,key;
 try{
  const user=await ai.user(),raw=await request.clone().text();
  if(raw.length>65000)return Response.json({error:'Request too large.'},{status:413});
  key=hex(await crypto.subtle.digest('SHA-256',bytes(JSON.stringify([user,feature,version,raw]))));
  const secret=await crypto.subtle.importKey('raw',await crypto.subtle.digest('SHA-256',bytes(env.GEMINI_API_KEY+'|private-cache-v1')),{name:'AES-GCM'},false,['encrypt','decrypt']);
  const claim=await ai.rpc('cache_claim',{key,scope:user,feature});
  if(claim.hit){
   const {iv,data}=claim.payload;
   const plain=await crypto.subtle.decrypt({name:'AES-GCM',iv:Uint8Array.from(iv),additionalData:bytes(key)},secret,Uint8Array.from(data));
   return Response.json(JSON.parse(new TextDecoder().decode(plain)),{headers:{'cache-control':'no-store','x-ca-cache':'hit'}});
  }
  if(claim.pending)return Response.json({error:'These details are already being processed. Please retry shortly.',code:'IN_PROGRESS'},{status:409,headers:{'retry-after':'5','cache-control':'no-store'}});
  lease=claim.lease;
  const response=await handler({request,env,ai});
  if(response.status===200){
   const body=await response.clone().json();
   if(!body.error){const iv=crypto.getRandomValues(new Uint8Array(12)),encrypted=await crypto.subtle.encrypt({name:'AES-GCM',iv,additionalData:bytes(key)},secret,bytes(JSON.stringify(body)));
    const published=await ai.rpc('cache_publish',{key,lease,ttl:86400,payload:{iv:[...iv],data:[...new Uint8Array(encrypted)]}}).catch(()=>null);
    if(published?.saved)lease=null;
   }
  }
  return response;
 }catch(e){return e.message==='AUTH_REQUIRED'?Response.json({error:'Please sign in again.'},{status:401,headers:{'cache-control':'no-store'}}):unavailable()}
 finally{if(lease)await ai.rpc('cache_release',{key,lease}).catch(()=>{})}
}
