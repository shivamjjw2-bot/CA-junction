-- Additive and inactive by default. Existing authentication/ownership is unchanged.
create schema if not exists ca_ai;
revoke all on schema ca_ai from public, anon, authenticated;
create table ca_ai.settings(singleton boolean primary key default true check(singleton), enabled boolean not null default false);
insert into ca_ai.settings values(true,false);
create table ca_ai.models(
 id text primary key, enabled boolean not null default false, free_verified boolean not null default false,
 features text[] not null, pdf boolean not null default false,
 rpm integer not null check(rpm>0), tpm integer not null check(tpm>0), rpd integer not null check(rpd>0),
 input_limit integer not null check(input_limit>0), output_limit integer not null check(output_limit>0),
 -- Start only after a full provider reset, or independently reconcile existing usage first.
 starts_at timestamptz not null, verified_until timestamptz not null,
 evidence text not null, cooldown_until timestamptz, failures integer not null default 0,
 check(verified_until>starts_at), check(length(evidence)>10)
);
create table ca_ai.events(
 id uuid primary key default gen_random_uuid(), model text not null references ca_ai.models,
 user_id uuid not null, feature text not null, created_at timestamptz not null default clock_timestamp(),
 input_tokens integer not null check(input_tokens>0), output_tokens integer not null default 0,
 status integer, success boolean, latency_ms integer, finished_at timestamptz
);
create index ca_ai_events_model_time on ca_ai.events(model,created_at);
create index ca_ai_events_user_time on ca_ai.events(user_id,created_at);
create table ca_ai.cache(
 key text primary key, scope text not null, feature text not null,
 lease uuid, lease_until timestamptz, payload jsonb, expires_at timestamptz,
 hits bigint not null default 0, created_at timestamptz not null default clock_timestamp()
);
create table ca_ai.control_log(id bigint generated always as identity primary key,user_id uuid,enabled boolean,created_at timestamptz default now());
alter table ca_ai.settings enable row level security;
alter table ca_ai.models enable row level security;
alter table ca_ai.events enable row level security;
alter table ca_ai.cache enable row level security;
alter table ca_ai.control_log enable row level security;

create table ca_ai.intake(model text not null,user_id uuid not null,created_at timestamptz not null default clock_timestamp());
create index ca_ai_intake_time on ca_ai.intake(created_at);
create index ca_ai_events_time on ca_ai.events(created_at);
create table ca_ai.metrics(feature text primary key,hits bigint not null default 0,misses bigint not null default 0,waiting bigint not null default 0);
alter table ca_ai.intake enable row level security;
alter table ca_ai.metrics enable row level security;

create table ca_ai.jobs(key text primary key,checkpoint jsonb,lease uuid,lease_until timestamptz,expires_at timestamptz);
alter table ca_ai.jobs enable row level security;

-- This service-only entry point is intentionally not granted to any browser role.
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
  delete from ca_ai.jobs where key in (select key from ca_ai.jobs where expires_at<t-interval '1 day' and coalesce(lease_until,t-interval '1 second')<t limit 200);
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
 elsif p_action='job_claim' then
  if length(p_payload->>'key')<>64 then raise exception 'invalid job'; end if;
  if exists(select 1 from ca_ai.jobs where key=p_payload->>'key' and lease_until>t) then return '{"pending":true}'; end if;
  rid:=gen_random_uuid();
  insert into ca_ai.jobs(key,lease,lease_until,expires_at) values(p_payload->>'key',rid,t+interval '4 minutes',t+interval '12 hours') on conflict(key) do update set lease=rid,lease_until=t+interval '4 minutes',checkpoint=case when ca_ai.jobs.expires_at>t then ca_ai.jobs.checkpoint else null end;
  return (select jsonb_build_object('lease',rid,'checkpoint',checkpoint) from ca_ai.jobs where key=p_payload->>'key');
 elsif p_action='job_save' then
  if octet_length((p_payload->'checkpoint')::text)>450000 then raise exception 'job too large'; end if;
  update ca_ai.jobs set checkpoint=p_payload->'checkpoint',expires_at=least(t+interval '7 days',(p_payload->>'expires_at')::timestamptz) where key=p_payload->>'key' and lease=(p_payload->>'lease')::uuid and lease_until>t;
  return jsonb_build_object('saved',found);
 elsif p_action='job_release' then
  update ca_ai.jobs set lease=null,lease_until=null where key=p_payload->>'key' and lease=(p_payload->>'lease')::uuid;
  return '{"ok":true}';
 elsif p_action='cache_read' then
  select * into c from ca_ai.cache where key=p_payload->>'key' and scope=p_payload->>'scope' and expires_at>t and payload is not null;
  if found then
   insert into ca_ai.metrics(feature,hits) values(c.feature,1) on conflict(feature) do update set hits=ca_ai.metrics.hits+1;
   return jsonb_build_object('payload',c.payload);
  end if;
  return '{}';
 elsif p_action='cache_store' then
  if length(p_payload->>'key')<>64 or octet_length((p_payload->'payload')::text)>450000 or p_payload->>'scope'<>'public-education' then raise exception 'invalid shared result'; end if;
  insert into ca_ai.cache(key,scope,feature,payload,expires_at) values(p_payload->>'key','public-education',p_payload->>'feature',p_payload->'payload',t+interval '6 hours') on conflict(key) do update set payload=excluded.payload,expires_at=excluded.expires_at;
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
create or replace function public.ca_ai_set_enabled(p_enabled boolean) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not public.is_platform_owner() then raise exception 'owner required' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(729114026);
 if p_enabled is null then raise exception 'enabled is required'; end if;
 if p_enabled and not exists(select 1 from ca_ai.models where enabled and free_verified and starts_at<=now() and verified_until>now()) then raise exception 'No verified model is ready'; end if;
 update ca_ai.settings set enabled=p_enabled;
 insert into ca_ai.control_log(user_id,enabled) values(auth.uid(),p_enabled);
 return p_enabled;
end $$;
revoke all on function public.ca_ai_set_enabled(boolean) from public,anon;
grant execute on function public.ca_ai_set_enabled(boolean) to authenticated;
