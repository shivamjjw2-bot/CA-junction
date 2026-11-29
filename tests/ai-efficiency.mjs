import assert from 'node:assert/strict';
import {onRequestPost} from '../functions/api/ai-resume-draft.js';
import {createAiGateway} from '../functions/_lib/ai-router.js';
let authCalls=0,modelCalls=0,countCalls=0,releases=0,cached;
const draft=Object.fromEntries(['objective','education','qualifications','experience','projects','skills','achievements','languages','interests'].map(k=>[k,k==='objective'?'CA candidate with supplied finance experience.':'']));
globalThis.fetch=async(url,options)=>{
 if(url.includes('/auth/v1/user')){authCalls++;return Response.json({id:'student-a'})}
 if(url.includes('/rpc/ca_ai_control')){
  const {p_action:a,p_payload:p}=JSON.parse(options.body);
  if(a==='cache_claim')return Response.json(cached?{hit:true,payload:cached}:{lease:'test-lease'});
  if(a==='cache_publish'){cached=p.payload;return Response.json({saved:true})}
  if(a==='cache_release'){releases++;return Response.json({ok:true})}
  if(a==='config')return Response.json({enabled:true,models:[{id:'gemini-3.5-flash-lite',enabled:true,free_verified:true,features:['ai-resume-draft'],input_limit:200000,output_limit:10000}]});
  if(a==='preflight'||a==='reserve')return Response.json({allowed:true,id:'reservation'});
  if(a==='finish')return Response.json({ok:true});
 }
 if(url.endsWith(':countTokens')){countCalls++;return Response.json({totalTokens:1000})}
 if(url.endsWith(':generateContent')){modelCalls++;return Response.json({candidates:[{finishReason:'STOP',content:{parts:[{text:JSON.stringify(draft)}]}}]})}
 throw Error('Unexpected request');
};
const env={GEMINI_API_KEY:'test',CA_AI_DATABASE_SECRET:'sb_secret_test'};
const call=()=>onRequestPost({env,request:new Request('https://test/api/ai-resume-draft',{method:'POST',headers:{authorization:'Bearer test','content-type':'application/json'},body:JSON.stringify({master:'CA candidate with finance experience'})})});
assert.equal((await call()).status,200);assert.equal(authCalls,1);assert.equal(modelCalls,1);assert.equal(countCalls,1);assert.equal(releases,0);
assert.equal((await call()).status,200);assert.equal(authCalls,2,'Fresh request must reauthenticate');assert.equal(modelCalls,1);assert.equal(countCalls,1);
const gateway=createAiGateway({env,token:'test',feature:'ai-resume-draft'});
await gateway.generate('https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent',{method:'POST',body:JSON.stringify({contents:[],generationConfig:{maxOutputTokens:999999}})});
assert.equal(countCalls,1,'Reject unsupported output size before countTokens');
const before=authCalls;await gateway.generate('https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent',{method:'POST',signal:AbortSignal.abort(),body:'{}'});assert.equal(authCalls,before);
console.log('PASS: one auth call per resume request; zero provider calls on cache hit; no redundant release after publish; invalid/aborted requests avoid token counting');
