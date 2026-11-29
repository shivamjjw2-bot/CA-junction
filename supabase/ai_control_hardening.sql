create table ca_ai.intake(model text not null,user_id uuid not null,created_at timestamptz not null default clock_timestamp());
create index ca_ai_intake_time on ca_ai.intake(created_at);
create index ca_ai_events_time on ca_ai.events(created_at);
create table ca_ai.metrics(feature text primary key,hits bigint not null default 0,misses bigint not null default 0,waiting bigint not null default 0);
alter table ca_ai.intake enable row level security;
alter table ca_ai.metrics enable row level security;

create or replace function public.ca_ai_control(p_action text,p_payload jsonb default '{}') returns jsonb
language plpgsql security definer set search_path='' as $$
declare
 t timestamptz:=clock_timestamp(); day_start timestamptz;
 m ca_ai.models; e ca_ai.events; c ca_ai.cache; uid uuid; n bigint; used bigint; daily bigint; rid uuid;
begin
 -- Serialize the small quota transaction across users AND models; no network work inside lock.
 perform pg_advisory_xact_lock(729114026);
 day_start:=date_trunc('day',t at time zone 'America/Los_Angeles') at time zone 'America/Los_Angeles';
 if p_action='config' then
  return jsonb_build_object('enabled',(select enabled from ca_ai.settings),'models',coalesce((select jsonb_agg(to_jsonb(x)) from (select id,enabled,free_verified,features,pdf,input_limit,output_limit from ca_ai.models where starts_at<=t and verified_until>t and (cooldown_until is null or cooldown_until<=t)) x),'[]'::jsonb));
 elsif p_action='preflight' then
  if not (select enabled from ca_ai.settings) then return '{"allowed":false}'; end if;
  select * into m from ca_ai.models where id=p_payload->>'model';
  if not found or not m.enabled or not m.free_verified or m.starts_at>t or m.verified_until<=t or m.cooldown_until>t then return '{"allowed":false}'; end if;
  uid:=(p_payload->>'user_id')::uuid;
  if uid is null then return '{"allowed":false}'; end if;
  delete from ca_ai.intake where created_at<=t-interval '1 minute';
  select count(*) into n from ca_ai.intake where user_id=uid;
  if n>=6 then return '{"allowed":false}'; end if;
  select count(*) into n from ca_ai.intake where model=m.id;
  if n+1>floor(m.rpm*.8) then return '{"allowed":false}'; end if;
  insert into ca_ai.intake(model,user_id) values(m.id,uid);
  return '{"allowed":true}';
 elsif p_action='reserve' then
  delete from ca_ai.events where id in (select id from ca_ai.events where created_at<t-interval '31 days' limit 200);
  delete from ca_ai.cache where key in (select key from ca_ai.cache where coalesce(expires_at,created_at)<t-interval '1 day' and coalesce(lease_until,t-interval '1 second')<t limit 200);
  if not (select enabled from ca_ai.settings) then return '{"allowed":false,"reason":"disabled"}'; end if;
  select * into m from ca_ai.models where id=p_payload->>'model';
  if not found or not m.enabled or not m.free_verified or m.starts_at>t or m.verified_until<=t or m.cooldown_until>t then return '{"allowed":false,"reason":"disabled"}'; end if;
  uid:=(p_payload->>'user_id')::uuid;
  if uid is null or not (p_payload->>'feature'=any(m.features)) or (p_payload->>'input_tokens')::int not between 1 and m.input_limit then raise exception 'invalid reservation'; end if;
  select count(*) into n from ca_ai.events where user_id=uid and created_at>t-interval '1 minute';
  if n>=6 then return '{"allowed":false,"reason":"quota"}'; end if;
  select count(*) into n from ca_ai.events where user_id=uid and feature=p_payload->>'feature' and created_at>=day_start;
  if n>=100 then return '{"allowed":false,"reason":"quota"}'; end if;
  select count(*),coalesce(sum(input_tokens),0) into n,used from ca_ai.events where model=m.id and created_at>t-interval '1 minute';
  select count(*) into daily from ca_ai.events where model=m.id and created_at>=day_start;
  -- Reserve at most 80% RPM/TPM and 90% RPD; unfinished/failed calls still count.
  if n+1>floor(m.rpm*.8) or used+(p_payload->>'input_tokens')::int>floor(m.tpm*.8) or daily+1>floor(m.rpd*.9) then return '{"allowed":false,"reason":"quota"}'; end if;
  insert into ca_ai.events(model,user_id,feature,input_tokens) values(m.id,uid,p_payload->>'feature',(p_payload->>'input_tokens')::int) returning id into rid;
  return jsonb_build_object('allowed',true,'id',rid);
 elsif p_action='finish' then
  select * into e from ca_ai.events where id=(p_payload->>'id')::uuid for update;
  if not found or e.finished_at is not null then return '{"ok":true}'; end if;
  update ca_ai.events set finished_at=t,status=(p_payload->>'status')::int,success=coalesce((p_payload->>'success')::boolean,false),latency_ms=greatest(0,(p_payload->>'latency_ms')::int),input_tokens=greatest(input_tokens,coalesce((p_payload->>'input_tokens')::int,0)),output_tokens=greatest(0,coalesce((p_payload->>'output_tokens')::int,0)) where id=e.id;
  if (p_payload->>'status')::int=429 or (p_payload->>'status')::int>=500 then
   update ca_ai.models set failures=failures+1,cooldown_until=greatest(coalesce(cooldown_until,t),case when coalesce((p_payload->>'daily_exhausted')::boolean,false) then (date_trunc('day',t at time zone 'America/Los_Angeles')+interval '1 day') at time zone 'America/Los_Angeles' else t+make_interval(secs=>least(3600,greatest(60,coalesce((p_payload->>'cooldown_seconds')::int,60)))) end) where id=e.model;
  elsif (p_payload->>'status')::int in (400,401,403,404) then
   update ca_ai.models set enabled=false,failures=failures+1 where id=e.model;
  elsif coalesce((p_payload->>'success')::boolean,false) then update ca_ai.models set failures=0 where id=e.model;
  end if;
  return '{"ok":true}';
 elsif p_action='cache_claim' then
  if length(p_payload->>'key')<>64 or length(p_payload->>'scope')>80 then raise exception 'invalid cache key'; end if;
  select * into c from ca_ai.cache where key=p_payload->>'key' for update;
  if found and c.scope<>p_payload->>'scope' then raise exception 'cache scope mismatch'; end if;
  if found and c.payload is not null and c.expires_at>t then
   insert into ca_ai.metrics(feature,hits) values(p_payload->>'feature',1) on conflict(feature) do update set hits=ca_ai.metrics.hits+1;
   update ca_ai.cache set hits=hits+1 where key=c.key;
   return jsonb_build_object('hit',true,'payload',c.payload);
  end if;
  if found and c.lease_until>t then
   insert into ca_ai.metrics(feature,waiting) values(p_payload->>'feature',1) on conflict(feature) do update set waiting=ca_ai.metrics.waiting+1;
   return '{"pending":true}'; end if;
  insert into ca_ai.metrics(feature,misses) values(p_payload->>'feature',1) on conflict(feature) do update set misses=ca_ai.metrics.misses+1;
  rid:=gen_random_uuid();
  insert into ca_ai.cache(key,scope,feature,lease,lease_until) values(p_payload->>'key',p_payload->>'scope',p_payload->>'feature',rid,t+interval '4 minutes') on conflict(key) do update set lease=rid,lease_until=t+interval '4 minutes',payload=null;
  return jsonb_build_object('lease',rid);
 elsif p_action='cache_publish' then
  if octet_length((p_payload->'payload')::text)>450000 then raise exception 'cache payload too large'; end if;
  update ca_ai.cache set payload=p_payload->'payload',expires_at=t+make_interval(secs=>least(604800,greatest(60,(p_payload->>'ttl')::int))),lease=null,lease_until=null where key=p_payload->>'key' and lease=(p_payload->>'lease')::uuid and lease_until>t;
  return jsonb_build_object('saved',found);
 elsif p_action='cache_release' then
  update ca_ai.cache set lease=null,lease_until=null where key=p_payload->>'key' and lease=(p_payload->>'lease')::uuid;
  return '{"ok":true}';
 elsif p_action='cleanup' then
  delete from ca_ai.events where created_at<t-interval '31 days';
  delete from ca_ai.cache where coalesce(expires_at,created_at)<t-interval '1 day' and coalesce(lease_until,t-interval '1 second')<t;
  return '{"ok":true}';
 end if;
 raise exception 'unsupported action';
end $$;
revoke all on function public.ca_ai_control(text,jsonb) from public,anon,authenticated;
grant execute on function public.ca_ai_control(text,jsonb) to service_role;

create or replace function public.ca_ai_dashboard() returns jsonb language plpgsql security definer set search_path='' as $$
declare t timestamptz:=clock_timestamp(); start_day timestamptz;
begin
 if auth.uid() is null or not public.is_admin(auth.uid()) then raise exception 'admin required' using errcode='42501'; end if;
 start_day:=date_trunc('day',t at time zone 'America/Los_Angeles') at time zone 'America/Los_Angeles';
 return jsonb_build_object('enabled',(select enabled from ca_ai.settings),'owner',public.is_platform_owner(),'reset_at',(date_trunc('day',t at time zone 'America/Los_Angeles')+interval '1 day') at time zone 'America/Los_Angeles',
 'models',coalesce((select jsonb_agg(to_jsonb(x)) from (select m.*,count(e.id) filter(where e.created_at>=start_day) as requests_today,count(e.id) filter(where e.created_at>t-interval '1 minute') as requests_minute,coalesce(sum(e.input_tokens) filter(where e.created_at>t-interval '1 minute'),0) as tokens_minute,count(e.id) filter(where e.finished_at is null and e.created_at>t-interval '4 minutes') as active_requests from ca_ai.models m left join ca_ai.events e on e.model=m.id and e.created_at>=start_day group by m.id) x),'[]'::jsonb),
 'features',coalesce((select jsonb_agg(to_jsonb(x)) from (select feature,count(*) as requests,count(*) filter(where success) as provider_completed,count(*) filter(where success=false) as failed,round(avg(latency_ms)) as average_latency_ms from ca_ai.events where created_at>=start_day group by feature) x),'[]'::jsonb),
 'users',coalesce((select jsonb_agg(to_jsonb(x)) from (select user_id,feature,count(*) as requests from ca_ai.events where created_at>=start_day group by user_id,feature order by count(*) desc limit 100) x),'[]'::jsonb),
 'cache_hits',coalesce((select sum(hits) from ca_ai.metrics),0),'cache_misses',coalesce((select sum(misses) from ca_ai.metrics),0),'cache_waits',coalesce((select sum(waiting) from ca_ai.metrics),0),'cache_entries',(select count(*) from ca_ai.cache where payload is not null and expires_at>t));
end $$;
revoke all on function public.ca_ai_dashboard() from public,anon;
grant execute on function public.ca_ai_dashboard() to authenticated;
