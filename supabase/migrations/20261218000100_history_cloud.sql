begin;
create extension if not exists pg_cron;
create extension if not exists pg_net;
create schema if not exists idt_cloud;
revoke all on schema idt_cloud from public,anon,authenticated;
create table if not exists idt_cloud.jobs(
 path text primary key, due timestamptz default now(), attempts int default 0,
 checked timestamptz, priority int default 10);
create index if not exists idt_due on idt_cloud.jobs(priority,due,path);
create table if not exists idt_cloud.cells(
 k bigint primary key, samples bigint[] not null, record bytea not null check(length(record)=16));
create table if not exists idt_cloud.control(
 id boolean primary key default true check(id), ready boolean default false,
 lease timestamptz, changed boolean default true, published timestamptz,
 version bigint, size int, last_run timestamptz, problem text, requests bigint default 0,
 cooldown timestamptz, failures int default 0);
insert into idt_cloud.control(id) values(true) on conflict do nothing;
create table if not exists idt_cloud.budget(day date primary key, bytes bigint, hits int);

-- Samples pack epoch seconds and the absolute timestamp median in 1/10000 dBm.
-- Replays cannot inflate the distinct timestamp count.
create or replace function idt_cloud.le(n bigint, width int) returns bytea
language sql immutable strict as $$
 select string_agg(set_byte(decode('00','hex'),0,((n>>(8*i))&255)::int),''::bytea order by i)
 from generate_series(0,width-1) i
$$;
create or replace function idt_cloud.merge_cell(key_ bigint, incoming bigint[]) returns boolean
language plpgsql set search_path=pg_catalog,idt_cloud as $$
declare old bigint[]; merged bigint[]; rec bytea;
begin
 select samples into old from cells where k=key_;
 -- Keep the first validated observation when a later scan repeats a timestamp.
 select array_agg(v order by t) into merged from (
   select distinct on (v/10000000) v/10000000 t,v
   from unnest(old||incoming) with ordinality u(v,i) order by v/10000000,i
 ) d;
 if old=merged or merged is null then return false; end if;
 select le(key_,4)||le(round(-percentile_cont(.5) within group(order by med)/1000)::bigint,2)
    ||le(cardinality(merged),4)||le(min(day),2)||le(max(day),2)||le(count(*),2)
 into rec from (
   select v/864000000000 as day,percentile_cont(.5) within group(order by v%10000000) med
   from unnest(merged) v group by 1
 ) days;
 insert into cells values(key_,merged,rec)
 on conflict(k) do update set samples=excluded.samples,record=excluded.record;
 return true;
end $$;

create or replace function public.idt_worker(op text, payload jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog,idt_cloud as $$
declare s control; item jsonb; res jsonb; n int; dirty boolean:=false;
begin
 if op='allow' then
   n:=(payload->>'bytes')::int;
   if n<0 or n>4000000 then return 'false'; end if;
   insert into budget values(current_date,n,1) on conflict(day) do update
     set bytes=budget.bytes+n,hits=budget.hits+1
     where budget.bytes+n<=16000000 and budget.hits<2000;
   return to_jsonb(found);
 end if;
 select * into s from control where id for update;
 if op='status' then
   return to_jsonb(s)-'lease'||jsonb_build_object('cells',(select count(*) from cells),
     'pending',(select count(*) from jobs where checked is null),
     'db_bytes',pg_database_size(current_database()),'today',(select to_jsonb(b) from budget b where day=current_date));
 elsif op='seed' and not s.ready then
   if not exists(select 1 from vault.secrets where name='idt_job') then
     perform vault.create_secret(payload->>'token','idt_job');
   end if;
   insert into jobs(path,priority) select value#>>'{}',10 from jsonb_array_elements(payload->'jobs')
      on conflict do nothing;
   insert into cells select (v->>0)::bigint,array(select jsonb_array_elements_text(v->2)::bigint),
     decode(v->>1,'hex') from jsonb_array_elements(payload->'cells') v
     on conflict(k) do update set samples=excluded.samples,record=excluded.record;
 elsif op='enable' and not s.ready then
   if (select count(*) from cells)<>(payload->>'count')::int or not exists(select from jobs)
     then raise exception 'incomplete'; end if;
   update control set ready=true where id;
 elsif op='claim' and s.ready then
   if s.lease>now() or s.cooldown>now() then return '{}'; end if;
   if pg_database_size(current_database())>=340000000 or
     (select coalesce(sum((metadata->>'size')::bigint),0) from storage.objects)>750000000
     or (select count(*) from cells)>235000 then
     update control set problem='Free budget pause',cooldown=now()+interval '1 day' where id;
     return '{}';
   end if;
   update control set last_run=now(),lease=now()+interval '3 minutes' where id;
   select jsonb_agg(path) into res from (select path from jobs where due<=now()
      order by priority,due,path limit 12) j;
   return jsonb_build_object('paths',coalesce(res,'[]'),'publish',s.published is null or
     s.published<now()-interval '24 hours','dirty',s.changed);
 elsif op='save' and s.ready then
   for item in select value from jsonb_array_elements(payload->'cells') loop
     if merge_cell((item->>0)::bigint,array(select jsonb_array_elements_text(item->1)::bigint)) then
       dirty:=true;
     end if;
   end loop;
   update jobs set checked=now(),attempts=0,priority=20,due=now()+interval '30 days'
      where path in (select jsonb_array_elements_text(payload->'done'));
   insert into jobs(path,priority) select value#>>'{}',15-split_part(value#>>'{}','/',2)::int
      from jsonb_array_elements(payload->'children') on conflict do nothing;
   update control set changed=changed or dirty,requests=requests+jsonb_array_length(payload->'done'),
     failures=0,problem=null where id;
   return to_jsonb(dirty);
 elsif op='page' then
   select jsonb_build_object('data',encode(string_agg(record,''::bytea order by k),'base64'),'last',max(k))
   into res from (select k,record from cells where k>(payload->>'after')::bigint order by k limit 20000) q;
   return res;
 elsif op='published' and s.ready then
   update control set changed=false,published=now(),version=(payload->>'version')::bigint,
     size=(payload->>'size')::int,problem=null where id;
 elsif op='failure' then
   update jobs set attempts=attempts+1,due=now()+interval '1 hour' where path=payload->>'path';
   update control set problem=left(payload->>'reason',80),lease=null,failures=failures+1,
     cooldown=now()+make_interval(secs=>least(86400,greatest(coalesce((payload->>'delay')::int,0),600*(1<<least(failures,7))))) where id;
 elsif op='finish' then update control set lease=null where id;
 else raise exception 'unknown or disabled operation'; end if;
 return 'true';
end $$;
revoke all on function public.idt_worker(text,jsonb) from public,anon,authenticated;
grant execute on function public.idt_worker(text,jsonb) to service_role;
commit;
