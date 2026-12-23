begin;
set local lock_timeout='5s';
-- Acknowledge older clients so they clear their offline retry queues.
-- No tile is saved, scheduled or promoted.
create or replace function public.queue_signal_areas(tiles int[]) returns boolean
language sql immutable set search_path=pg_catalog as $$ select true $$;

select cron.unschedule(jobid) from cron.job where jobname='signalsafe-route-demand';
create or replace function idt_cloud.route_dispatch() returns void
language plpgsql set search_path=pg_catalog as $$ begin return; end $$;

-- Restore normal zoom-10 priority and the refresh interval for checked jobs.
update idt_cloud.jobs
set priority=case when checked is null then 5 else 20 end,
    due=case when checked is null then due else greatest(due,checked+interval '30 days') end
where priority=-1 and split_part(path,'/',2)='10';

-- Preserve historical records, but retire outstanding requests permanently.
alter table idt_cloud.route_demand add column if not exists retired_at timestamptz;
update idt_cloud.route_demand set retired_at=now()
 where dispatched is null and retired_at is null;
create or replace function public.signal_area_totals() returns jsonb
language sql stable security definer set search_path=pg_catalog,idt_cloud as $$
 select jsonb_build_object('areas',count(*),'waiting',0,
 'sent',count(dispatched),'last',max(dispatched),'retired',count(retired_at),
 'regions',(select count(*) from regions where built>0),
 'validationQueue',(select count(*) from regions where revision>built),
 'estimated',(select coalesce(sum((metrics->>'estimated')::int),0) from regions),
 'tested',(select coalesce(sum((metrics->>'tested')::int),0) from regions),
 'errors',(select count(*) from regions where last_error is not null))
 from route_demand
$$;
notify pgrst,'reload schema';
commit;
