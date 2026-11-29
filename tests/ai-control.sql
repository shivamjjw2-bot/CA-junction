-- All fixtures roll back. This validates the actual installed functions without spending AI quota.
begin;
do $$
declare result jsonb; rid uuid; lease_id uuid; old_lease uuid; i integer; blocked boolean:=false; test_user uuid:=gen_random_uuid();
begin
 if has_function_privilege('anon','public.ca_ai_control(text,jsonb)','execute') or has_function_privilege('authenticated','public.ca_ai_control(text,jsonb)','execute') then raise exception 'browser can mutate quota'; end if;
 if not has_function_privilege('service_role','public.ca_ai_control(text,jsonb)','execute') then raise exception 'server lacks access'; end if;
 begin perform public.ca_ai_set_enabled(true); exception when insufficient_privilege then blocked:=true; end;
 if not blocked then raise exception 'owner check missing'; end if;
 insert into ca_ai.models(id,enabled,free_verified,features,pdf,rpm,tpm,rpd,input_limit,output_limit,starts_at,verified_until,evidence)
 values('__test__',true,true,array['test'],true,15,250000,500,250000,32000,now()-interval '1 hour',now()+interval '1 hour','Transaction-only synthetic fixture');
 update ca_ai.settings set enabled=true;
 for i in 1..12 loop
  result:=public.ca_ai_control('preflight',jsonb_build_object('model','__test__','user_id',gen_random_uuid()));
  if result->>'allowed'<>'true' then raise exception 'intake failed'; end if;
 end loop;
 result:=public.ca_ai_control('preflight',jsonb_build_object('model','__test__','user_id',gen_random_uuid()));
 if result->>'allowed'<>'false' then raise exception 'intake overflow'; end if;
 for i in 1..12 loop
  result:=public.ca_ai_control('reserve',jsonb_build_object('model','__test__','user_id',gen_random_uuid(),'feature','test','input_tokens',10));
  if result->>'allowed'<>'true' then raise exception 'reservation % failed',i; end if;
  rid:=(result->>'id')::uuid;
 end loop;
 result:=public.ca_ai_control('reserve',jsonb_build_object('model','__test__','user_id',gen_random_uuid(),'feature','test','input_tokens',10));
 if result->>'allowed'<>'false' then raise exception 'RPM overflow'; end if;
 perform public.ca_ai_control('finish',jsonb_build_object('id',rid,'status',429,'success',false,'latency_ms',12,'daily_exhausted',true));
 if not exists(select 1 from ca_ai.models where id='__test__' and cooldown_until>now()) then raise exception 'no durable cooldown'; end if;
 insert into ca_ai.models(id,enabled,free_verified,features,pdf,rpm,tpm,rpd,input_limit,output_limit,starts_at,verified_until,evidence)
 values('__tokens__',true,true,array['test'],true,100,1000,500,1000,100,now()-interval '1 hour',now()+interval '1 hour','Transaction-only synthetic fixture'),
 ('__daily__',true,true,array['test'],true,100,250000,2,250000,100,now()-interval '1 hour',now()+interval '1 hour','Transaction-only synthetic fixture'),
 ('__student__',true,true,array['test'],true,100,250000,500,250000,100,now()-interval '1 hour',now()+interval '1 hour','Transaction-only synthetic fixture');
 result:=public.ca_ai_control('reserve',jsonb_build_object('model','__tokens__','user_id',gen_random_uuid(),'feature','test','input_tokens',800));
 if result->>'allowed'<>'true' then raise exception 'token boundary rejected'; end if;
 result:=public.ca_ai_control('reserve',jsonb_build_object('model','__tokens__','user_id',gen_random_uuid(),'feature','test','input_tokens',1));
 if result->>'allowed'<>'false' then raise exception 'TPM overflow'; end if;
 perform public.ca_ai_control('reserve',jsonb_build_object('model','__daily__','user_id',gen_random_uuid(),'feature','test','input_tokens',10));
 result:=public.ca_ai_control('reserve',jsonb_build_object('model','__daily__','user_id',gen_random_uuid(),'feature','test','input_tokens',10));
 if result->>'allowed'<>'false' then raise exception 'RPD overflow'; end if;
 for i in 1..6 loop perform public.ca_ai_control('reserve',jsonb_build_object('model','__student__','user_id',test_user,'feature','test','input_tokens',10)); end loop;
 result:=public.ca_ai_control('reserve',jsonb_build_object('model','__student__','user_id',test_user,'feature','test','input_tokens',10));
 if result->>'allowed'<>'false' then raise exception 'student limit overflow'; end if;
 result:=public.ca_ai_control('job_claim',jsonb_build_object('key',repeat('c',64)));old_lease:=(result->>'lease')::uuid;
 result:=public.ca_ai_control('job_claim',jsonb_build_object('key',repeat('c',64)));
 if result->>'pending'<>'true' then raise exception 'parallel document job'; end if;
 update ca_ai.jobs set lease_until=now()-interval '1 second' where key=repeat('c',64);
 result:=public.ca_ai_control('job_claim',jsonb_build_object('key',repeat('c',64)));lease_id:=(result->>'lease')::uuid;
 result:=public.ca_ai_control('job_save',jsonb_build_object('key',repeat('c',64),'lease',old_lease,'checkpoint','{}'::jsonb,'expires_at',now()+interval '1 hour'));
 if result->>'saved'<>'false' then raise exception 'stale worker overwrote checkpoint'; end if;
 result:=public.ca_ai_control('job_save',jsonb_build_object('key',repeat('c',64),'lease',lease_id,'checkpoint',jsonb_build_object('calls',1),'expires_at',now()+interval '1 hour'));
 if result->>'saved'<>'true' then raise exception 'current worker cannot save'; end if;
 result:=public.ca_ai_control('cache_claim',jsonb_build_object('key',repeat('a',64),'scope','user-a','feature','test'));lease_id:=(result->>'lease')::uuid;
 result:=public.ca_ai_control('cache_claim',jsonb_build_object('key',repeat('a',64),'scope','user-a','feature','test'));
 if result->>'pending'<>'true' then raise exception 'dedup failed'; end if;
 perform public.ca_ai_control('cache_publish',jsonb_build_object('key',repeat('a',64),'lease',lease_id,'ttl',60,'payload',jsonb_build_object('encrypted','fixture')));
 result:=public.ca_ai_control('cache_claim',jsonb_build_object('key',repeat('a',64),'scope','user-a','feature','test'));
 if result->>'hit'<>'true' then raise exception 'cache miss'; end if;
 blocked:=false;
 begin perform public.ca_ai_control('cache_claim',jsonb_build_object('key',repeat('a',64),'scope','user-b','feature','test')); exception when others then blocked:=true; end;
 if not blocked then raise exception 'private scope leak'; end if;
 perform public.ca_ai_control('cache_store',jsonb_build_object('key',repeat('b',64),'scope','public-education','feature','trend-analysis','payload',jsonb_build_object('validated',true)));
 result:=public.ca_ai_control('cache_read',jsonb_build_object('key',repeat('b',64),'scope','public-education'));
 if result->'payload'->>'validated'<>'true' then raise exception 'shared cache miss'; end if;
 if ('2026-03-09 00:00'::timestamp at time zone 'America/Los_Angeles')<>timestamptz '2026-03-09 07:00Z' or ('2026-11-02 00:00'::timestamp at time zone 'America/Los_Angeles')<>timestamptz '2026-11-02 08:00Z' then raise exception 'DST reset failure'; end if;
end $$;
select 'PASS: permissions, owner check, quota ceiling, persistent cooldown, deduplication, private scope, Pacific DST' as result;
rollback;
