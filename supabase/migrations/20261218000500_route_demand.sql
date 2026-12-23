begin;
-- One row per coarse map tile. No device, trip, endpoints or search history.
create table if not exists idt_cloud.route_demand(
 tile int primary key, requested date not null, dispatched timestamptz);
create index if not exists route_waiting on idt_cloud.route_demand(requested) where dispatched is null;
create or replace function public.queue_signal_areas(tiles int[]) returns boolean
language plpgsql security definer set search_path=pg_catalog,idt_cloud as $$
begin
 if coalesce(cardinality(tiles),0) not between 1 and 128 or exists
   (select from unnest(tiles) t where t is null or t/1024 not between 705 and 790 or t%1024 not between 394 and 495)
   then return false; end if;
 insert into route_demand(tile,requested)
 select distinct t,current_date from unnest(tiles) t order by t
 on conflict(tile) do update set requested=current_date,dispatched=null
 where route_demand.dispatched<now()-interval '30 days';
 return true;
end $$;
revoke all on function public.queue_signal_areas(int[]) from public;
grant execute on function public.queue_signal_areas(int[]) to anon,authenticated,service_role;

-- Reuse the existing budgeted worker, its operator list, seasons and validation.
create or replace function idt_cloud.route_dispatch() returns void
language plpgsql set search_path=pg_catalog,idt_cloud as $$
declare item record; x int; y int;
begin
 if not exists(select from control where ready and (cooldown is null or cooldown<=now()))
   or pg_database_size(current_database())>=340000000 then return; end if;
 for item in select tile from route_demand where dispatched is null
     order by requested,tile limit 2 for update skip locked loop
   x:=item.tile/1024; y:=item.tile%1024;
   insert into jobs(path,priority)
    select op||'-coverage-'||yr||'/10/'||x||'/'||y,-1
    from unnest(array[1,2,4,5]) op,generate_series(2025,2026) yr
    on conflict(path) do update set priority=-1,due=least(jobs.due,now())
    where jobs.attempts=0 and (jobs.checked is null or jobs.checked<now()-interval '7 days');
   -- Re-evaluate existing data once per day. New data already triggers regional rebuilds.
   update regions set revision=revision+1,next_run=now()
    where revision=built and built>0 and next_run<=now()
      and id/100 between floor(degrees(atan(sinh(pi()*(1-2.0*(y+1)/1024))))/2)
                     and floor(degrees(atan(sinh(pi()*(1-2.0*y/1024))))/2)
      and id%100 between floor((x*360.0/1024-180)/2) and floor(((x+1)*360.0/1024-180)/2);
   update route_demand set dispatched=now() where tile=item.tile;
 end loop;
end $$;
revoke all on function idt_cloud.route_dispatch() from public,anon,authenticated;
select cron.schedule('signalsafe-route-demand','*/5 * * * *','select idt_cloud.route_dispatch()');
create or replace function public.signal_area_totals() returns jsonb
language sql stable security definer set search_path=pg_catalog,idt_cloud as $$
 select jsonb_build_object('areas',count(*),'waiting',count(*) filter(where dispatched is null),
 'sent',count(dispatched),'last',max(dispatched),
 'regions',(select count(*) from regions where built>0),
 'validationQueue',(select count(*) from regions where revision>built),
 'estimated',(select coalesce(sum((metrics->>'estimated')::int),0) from regions),
 'tested',(select coalesce(sum((metrics->>'tested')::int),0) from regions),
 'errors',(select count(*) from regions where last_error is not null))
 from route_demand
$$;
revoke all on function public.signal_area_totals() from public;
grant execute on function public.signal_area_totals() to anon,authenticated,service_role;
notify pgrst,'reload schema';
commit;
