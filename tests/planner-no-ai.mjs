import assert from 'node:assert/strict';
import {onRequestPost} from '../functions/api/ai-planner.js';
let provider=0;
globalThis.fetch=async url=>{if(String(url).includes('/auth/'))return Response.json({id:'student'});if(String(url).includes('generativelanguage')){provider++;throw Error('No AI allowed')}return new Response('<p>Chapter 1: Accounting</p><p>Chapter 2: Statements</p>')};
for(const stage of ['first_study','revision']){
 const response=await onRequestPost({env:{},request:new Request('https://cajunction.in/api/ai-planner',{method:'POST',headers:{authorization:'Bearer test','content-type':'application/json'},body:JSON.stringify({level:'Foundation',subjects:['Accounting'],subject_count:1,days:3,daily_hours:2,study_stage:stage})})});
 assert.equal(response.status,200);const result=await response.json();assert.equal(result.schedule.length,3);
 for(const day of result.schedule)assert.equal(day.sessions.reduce((n,s)=>n+s.study_minutes,0),120);
 assert.match(result.workload.note,/starting budgets/);assert.equal(provider,0);
}
console.log('PASS: planner works without provider key, zero AI requests, both stages, exact daily time budget');
