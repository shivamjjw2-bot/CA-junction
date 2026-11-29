const sb=window.CA_APP?.supabase,$=id=>document.getElementById(id);let state;
function rows(id,items){const target=$(id);target.replaceChildren();for(const cells of items){const tr=document.createElement('tr');for(const value of cells){const td=document.createElement('td');td.textContent=String(value);tr.append(td)}target.append(tr)}}
async function refresh(){
 $('refresh').disabled=true;
 try{
  if(!sb)throw Error('Authentication unavailable.');
  const {data:auth,error:sessionError}=await sb.auth.getSession();
  if(sessionError)throw Error('Unable to load your admin session.');
  if(!auth.session){
   const origin='https://work-ai-routing-quota-contro.ca-junction.pages.dev';
   const status=$('status'),link=document.createElement('a');status.textContent='Admin sign-in required. ';
   if(location.origin===origin){link.href='#';link.textContent='Sign in with Google';link.onclick=async e=>{e.preventDefault();const {error}=await sb.auth.signInWithOAuth({provider:'google',options:{redirectTo:origin+'/ai-performance'}});if(error)status.textContent='Google sign-in could not start.'}}
   else{link.href=location.hostname.endsWith('.ca-junction.pages.dev')?origin+'/ai-performance':'/admin';link.textContent='Open admin sign-in'}
   status.append(link);$('toggle').hidden=true;return;
  }
  const {data,error}=await sb.rpc('ca_ai_dashboard');if(error)throw Error('Sign in as an approved admin. If already signed in, the usage service may be unavailable.');state=data;
  $('status').textContent='Updated '+new Date().toLocaleTimeString();
  $('summary').textContent=(data.enabled?'New AI requests enabled. ':'New AI requests paused. ')+data.cache_hits+' cache hits · '+data.cache_misses+' misses · '+data.cache_waits+' duplicate requests held · '+data.cache_entries+' valid cached results.';
  $('reset').textContent='Next provider daily reset: '+new Date(data.reset_at).toLocaleString();
  $('toggle').hidden=!data.owner;$('toggle').textContent=data.enabled?'Pause new AI requests':'Enable verified models';
  if(data.owner&&!$('check-models')){
   const check=document.createElement('button');check.id='check-models';check.textContent='Check model availability';$('refresh').after(check);
   check.onclick=async()=>{check.disabled=true;try{
    const {data:{session}}=await sb.auth.getSession();if(!session)throw Error('Sign in again.');
    const r=await fetch('/api/ai-model-availability',{headers:{authorization:'Bearer '+session.access_token},cache:'no-store'});
    const result=await r.json();if(!r.ok)throw Error(result.error||'Check failed.');
    $('status').textContent=data.models.map(m=>m.id+': '+(result.models.some(x=>x.id===m.id)?'available':result.complete?'not listed':'not confirmed')).join(' · ');
   }catch(e){$('status').textContent=e.message}finally{check.disabled=false}};
  }
  rows('models',data.models.map(m=>{const percent=100*Math.max(m.requests_today/m.rpd,m.requests_minute/m.rpm,m.tokens_minute/m.tpm);const cooldown=m.cooldown_until&&new Date(m.cooldown_until)>new Date();const valid=m.free_verified&&new Date(m.verified_until)>new Date();return[m.id,!m.enabled||!valid?'Disabled / unverified':cooldown?'Cooling down until '+new Date(m.cooldown_until).toLocaleTimeString():new Date(m.starts_at)>new Date()?'Waiting for safe quota start':'Eligible',m.requests_minute+' / '+m.rpm,m.tokens_minute+' / '+m.tpm,m.requests_today+' / '+m.rpd,m.active_requests,percent>=90?'Allocation stopped':percent>=80?'80% warning':percent>=60?'60% warning':'Within limits']}));
  rows('features',data.features.map(f=>[f.feature,f.requests,f.provider_completed,f.failed,f.average_latency_ms===null?'—':(f.average_latency_ms/1000).toFixed(1)+'s']));
  rows('users',data.users.map(u=>[u.user_id,u.feature,u.requests]));
 }catch(e){$('status').textContent=e.message;$('toggle').hidden=true}finally{$('refresh').disabled=false}
}
$('refresh').onclick=refresh;
$('toggle').onclick=async()=>{if(!state?.owner)return;$('toggle').disabled=true;try{const {error}=await sb.rpc('ca_ai_set_enabled',{p_enabled:!state.enabled});if(error)throw Error('The change was not applied. Only the owner can enable verified models or pause requests.');await refresh()}catch(e){$('status').textContent=e.message}finally{$('toggle').disabled=false}};
refresh();
