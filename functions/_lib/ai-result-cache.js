export async function cacheKey(parts){return [...new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(JSON.stringify(parts))))].map(x=>x.toString(16).padStart(2,'0')).join('')}
// Call only after authenticating and resolving the actual source bytes/version.
// handler must retain the feature's existing result validator.
export async function validatedCache({ai,feature,sourceVersion,handler}){
 const key=await cacheKey([feature,sourceVersion]);
 const claim=await ai.rpc('cache_claim',{key,scope:'public-education',feature});
 if(claim.hit)return Response.json({...claim.payload,reused:true},{headers:{'cache-control':'no-store'}});
 if(claim.pending)return Response.json({error:'This study resource is already being prepared. Please retry shortly.',code:'IN_PROGRESS'},{status:409,headers:{'retry-after':'5','cache-control':'no-store'}});
 try{
  const response=await handler();
  if(response.status===200){const data=await response.clone().json();if(!data.error)await ai.rpc('cache_publish',{key,lease:claim.lease,ttl:21600,payload:data}).catch(()=>{})}
  return response;
 }finally{await ai.rpc('cache_release',{key,lease:claim.lease}).catch(()=>{})}
}
