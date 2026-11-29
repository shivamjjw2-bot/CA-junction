import assert from 'node:assert/strict';
import {createAiGateway,BUSY_MESSAGE,control} from '../functions/_lib/ai-router.js';
const model={id:'gemini-3.5-flash-lite',enabled:true,free_verified:true,features:['test'],pdf:true,input_limit:200000,output_limit:32000};
const url='https://generativelanguage.googleapis.com/v1beta/models/'+model.id+':generateContent';
const options={method:'POST',body:JSON.stringify({contents:[{parts:[{text:'test'}]}],generationConfig:{maxOutputTokens:100}})};
let requests,config,reserved,allow,status,finished,count;
function reset(){requests=0;config={enabled:true,models:[{...model}]};reserved=0;allow=true;status=200;finished=[];count=123;}
async function fake(url,init){
 if(url.includes('/auth/v1/user'))return Response.json({id:'student-a'});
 if(url.includes('/rpc/')){const {p_action,p_payload}=JSON.parse(init.body);if(p_action==='config')return Response.json(config);if(p_action==='preflight')return Response.json({allowed:true});if(p_action==='reserve'){reserved++;return Response.json({allowed:allow,id:'r',reason:'quota'})}if(p_action==='finish'){finished.push(p_payload);return Response.json({ok:true})}throw Error(p_action)}
 if(url.endsWith(':countTokens'))return Response.json({totalTokens:count});
 if(url.endsWith(':generateContent')){requests++;return Response.json(status===200?{candidates:[{finishReason:'STOP',content:{parts:[{text:'complete'}]}}],usageMetadata:{promptTokenCount:150,candidatesTokenCount:5}}:{error:{message:'Sensitive provider detail'}},{status})}
 throw Error('Unexpected request');
}
const gateway=()=>createAiGateway({env:{CA_AI_DATABASE_SECRET:'server-only-test',GEMINI_API_KEY:'test'},token:'user-test',feature:'test',fetcher:fake});
reset();assert.equal((await gateway().generate(url,options)).status,200);assert.equal(reserved,1);assert.equal(requests,1);assert.equal(finished[0].input_tokens,150);
reset();allow=false;assert.equal((await gateway().generate(url,options)).status,429);assert.equal(requests,0);
reset();config.enabled=false;assert.equal((await gateway().generate(url,options)).status,503);assert.equal(requests,0);
reset();config.models[0].free_verified=false;await gateway().generate(url,options);assert.equal(requests,0);
reset();config.models[0].pdf=false;await gateway().generate(url,{...options,body:JSON.stringify({contents:[{parts:[{file_data:{file_uri:'test'}}]}],generationConfig:{maxOutputTokens:100}})});assert.equal(requests,0);
reset();count=999999;await gateway().generate(url,options);assert.equal(reserved,0);
reset();const bounded=gateway();for(let i=0;i<10;i++)await bounded.generate(url,options);assert.equal(requests,3);
reset();status=429;const response=await gateway().generate(url,options);assert.equal((await response.json()).error,BUSY_MESSAGE);assert.equal(finished[0].status,429);
reset();await gateway().generate('https://attacker.example/collect',options);assert.equal(requests,0);
reset();await gateway().generate(url,{...options,body:JSON.stringify({tools:[{googleSearch:{}}]})});assert.equal(requests,0);
reset();const failClosed=createAiGateway({env:{GEMINI_API_KEY:'test'},token:'test',feature:'test',fetcher:fake});await failClosed.generate(url,options);assert.equal(requests,0);
await control({CA_AI_DATABASE_SECRET:'sb_secret_fixture'},'config',{},async(url,init)=>{assert.equal(init.headers.apikey,'sb_secret_fixture');assert.equal(init.headers.authorization,undefined);return Response.json({enabled:false})});
console.log('PASS: durable reservation before generation, disabled/unverified/PDF gates, token cap, bounded attempts, sanitized 429, endpoint/tool restrictions, missing credential fails closed');

for(const mode of ['primary429','primaryQuota','both429']){
 reset();const second={...model,id:'gemini-3.1-flash-lite'};config.models.push(second);const calls=[];
 const router=createAiGateway({env:{CA_AI_DATABASE_SECRET:'test',GEMINI_API_KEY:'test'},token:'test',feature:'test',fetcher:async(u,i)=>{
  if(u.endsWith(':generateContent')){calls.push(u);status=mode==='both429'||(mode==='primary429'&&u.includes(model.id))?429:200}
  if(u.includes('/rpc/')){const b=JSON.parse(i.body);if(b.p_action==='reserve')allow=!(mode==='primaryQuota'&&b.p_payload.model===model.id)}
  return fake(u,i);
 }});
 assert.equal((await router.generate(url,options)).status,mode==='both429'?429:200);
 assert.equal(calls.length,mode==='primaryQuota'?1:2);assert.ok(calls.at(-1).includes(second.id));
}
console.log('PASS: backup after quota rejection or 429; both exhausted stops.');
