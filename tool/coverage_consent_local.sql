-- For an isolated empty PostgreSQL test cluster only.
create role anon;
create role authenticated;
create role service_role;
create schema auth;
create table auth.users(id uuid primary key,is_anonymous boolean,confirmed_at timestamptz);
create function auth.uid() returns uuid language sql as $$select current_setting('test.uid')::uuid$$;
insert into auth.users values ('11111111-1111-1111-1111-111111111111',false,now()),
 ('22222222-2222-2222-2222-222222222222',false,now());
\ir ../supabase/migrations/20261217000100_coverage_consent.sql
do $$
begin
 assert not has_function_privilege('anon','public.coverage_consent(text,text,text)','execute');
 assert not has_function_privilege('authenticated','public.coverage_relay(text,jsonb)','execute');
 assert not has_table_privilege('authenticated','coverage_private.packets','select');
end $$;
set test.uid='11111111-1111-1111-1111-111111111111';
set role authenticated;
select public.coverage_consent('enable',repeat('a',64),'india-v1');
set role service_role;
select public.coverage_relay('put',jsonb_build_object('trip',gen_random_uuid(),'hash',repeat('a',64),'body',repeat('x',500)));
set role authenticated;
set test.uid='22222222-2222-2222-2222-222222222222';
select public.coverage_consent('withdraw');
do $$begin assert public.coverage_consent('status',repeat('a',64))->>'enabled'='false'; end$$;
reset role;
do $$begin assert (select count(*) from coverage_private.packets)=1; end$$;
set test.uid='11111111-1111-1111-1111-111111111111';
select public.coverage_consent('withdraw');
do $$begin
 assert (select count(*) from coverage_private.packets)=0;
 assert public.coverage_relay('put',jsonb_build_object('hash',repeat('a',64)))->>'denied'='true';
end$$;
select public.coverage_consent('enable',repeat('b',64),'india-v1');
delete from auth.users where id=auth.uid();
do $$begin assert (select count(*) from coverage_private.grants)=0; end$$;
