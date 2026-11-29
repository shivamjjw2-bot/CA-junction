import assert from 'node:assert/strict';
import {privateCache} from '../functions/_lib/ai-private-cache.js';
import {validatedCache} from '../functions/_lib/ai-result-cache.js';
const entries=new Map();let user='user-a',runs=0;
async function rpc(action,p){
 const e=entries.get(p.key);
 if(action==='cache_claim'){
  if(e?.scope!==undefined&&e.scope!==p.scope)throw Error('scope');
  if(e?.payload)return{hit:true,payload:e.payload};if(e?.lease)return{pending:true};
  const lease=crypto.randomUUID();entries.set(p.key,{scope:p.scope,lease});return{lease};
 }
 if(action==='cache_publish'){assert.equal(e.lease,p.lease);e.payload=p.payload;return{saved:true}}
 if(action==='cache_release'){if(e?.lease===p.lease)delete e.lease;return{ok:true}}
 throw Error(action);
}
globalThis.fetch=async(url,init)=>url.includes('/auth/')?Response.json({id:user}):Response.json(await rpc(JSON.parse(init.body).p_action,JSON.parse(init.body).p_payload));
const call=handler=>privateCache({env:{CA_AI_DATABASE_SECRET:'server-test',GEMINI_API_KEY:'test'},feature:'resume',version:'v1',request:new Request('https://test/api',{method:'POST',headers:{authorization:'Bearer test'},body:'private career facts'}),handler});
let release;const first=call(async()=>{runs++;await new Promise(r=>release=r);return Response.json({objective:'private output'})});
while(!release)await new Promise(r=>setTimeout(r,1));
assert.equal((await call(()=>{throw Error('duplicate generation')})).status,409);release();assert.equal((await first).status,200);
assert.equal((await call(()=>{throw Error('cache miss')})).status,200);assert.equal(runs,1);
assert(!JSON.stringify([...entries.values()]).includes('private output'),'stored payload must be encrypted');
user='user-b';await call(async()=>{runs++;return Response.json({objective:'different student'})});assert.equal(runs,2);
user='user-c';await call(async()=>Response.json({error:'failed'},{status:503}));await call(async()=>{runs++;return Response.json({objective:'retry successful'})});assert.equal(runs,3);
const shared={ai:{rpc},feature:'education',sourceVersion:['v1','pdf-hash-one']};
let generations=0;const handler=async()=>{generations++;return Response.json({validated:true})};
await validatedCache({...shared,handler});await validatedCache({...shared,handler});assert.equal(generations,1);
await validatedCache({...shared,sourceVersion:['v1','pdf-hash-two'],handler});assert.equal(generations,2);
console.log('PASS: concurrent duplicate suppression, private encryption/user isolation, failures not cached, shared validated reuse, source-hash invalidation');
