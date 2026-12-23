begin;
create or replace function idt_cloud.region(k bigint) returns int
language sql immutable strict parallel safe as $$
 select ((k/128000/888)*100+((k/8)%16000+28000)/848)::int
$$;
create index if not exists idt_regions on idt_cloud.cells(idt_cloud.region(k),k);
create table if not exists idt_cloud.regions(
 id int primary key, revision bigint default 1, built bigint default 0,
 version bigint default 0, next_run timestamptz default now(),
 metrics jsonb, bytes int, last_error text);
insert into idt_cloud.regions(id) select distinct idt_cloud.region(k) from idt_cloud.cells
on conflict do nothing;
create or replace function idt_cloud.mark_region() returns trigger language plpgsql
set search_path=pg_catalog,idt_cloud as $$
begin
 insert into regions(id) values(region(new.k)) on conflict(id)
 do update set revision=regions.revision+1;
 return new;
end $$;
drop trigger if exists idt_region_changed on idt_cloud.cells;
create trigger idt_region_changed after insert or update of record on idt_cloud.cells
 for each row execute function idt_cloud.mark_region();
create or replace function public.idt_region_job(op text,p jsonb default '{}') returns jsonb
language plpgsql security definer set search_path=pg_catalog,idt_cloud as $$
declare job regions; result jsonb;
begin
 if op='claim' then
   if pg_database_size(current_database())>=340000000 or
      (select coalesce(sum((metadata->>'size')::bigint),0) from storage.objects)>=740000000 then
      return '{}'; end if;
   select * into job from regions where revision>built and next_run<=now()
    order by next_run, id for update skip locked limit 1;
   if not found then return '{}'; end if;
   update regions set next_run=now()+interval '10 minutes' where id=job.id;
   select jsonb_build_object('id',job.id,'revision',job.revision,'version',job.version,
     'data',encode(string_agg(record,''::bytea order by k),'base64'))
     into result from cells where region(k)=job.id;
   return result;
 elsif op='done' then
   update regions set built=(p->>'revision')::bigint,version=(p->>'version')::bigint,
     bytes=(p->>'bytes')::int,metrics=p->'metrics',next_run=now()+interval '24 hours',last_error=null
     where id=(p->>'id')::int and version<(p->>'version')::bigint;
 elsif op='error' then
   update regions set last_error=left(p->>'error',90),next_run=now()+interval '1 hour' where id=(p->>'id')::int;
 elsif op='status' then
   return (select jsonb_build_object('regions',count(*),'published',count(*) filter(where built>0),
     'errors',count(last_error),'bytes',sum(bytes),'measured',sum((metrics->>'measured')::int),
     'estimated',sum((metrics->>'estimated')::int),'accepted',sum((metrics->>'accepted')::int),
     'tested',sum((metrics->>'tested')::int)) from regions);
 else raise exception 'Unknown operation'; end if;
 return to_jsonb(found);
end $$;
revoke all on function public.idt_region_job(text,jsonb) from public,anon,authenticated;
grant execute on function public.idt_region_job(text,jsonb) to service_role;
commit;
