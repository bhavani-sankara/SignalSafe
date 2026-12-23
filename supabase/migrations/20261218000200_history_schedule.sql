begin;
-- Preserve the queue from the PC. Also rescan from zoom 7 to discover
-- future measurements inside previously empty regions and completed tiles.
insert into idt_cloud.jobs(path,priority)
select op||'-coverage-'||yr||'/7/'||x||'/'||y,9
from unnest(array[1,2,4,5]) op,generate_series(2025,2026) yr,
     generate_series(88,98) x, generate_series(49,61) y
on conflict do nothing;

create or replace function idt_cloud.tick() returns void
language plpgsql set search_path=pg_catalog,idt_cloud as $$
declare target text; credential text;
begin
 if not exists(select 1 from control where ready and (lease is null or lease<now())
    and (cooldown is null or cooldown<now())) then return; end if;
 if not exists(select 1 from jobs where due<=now()) and
    not exists(select from control where changed and (published is null or published<now()-interval '24 hours'))
    then return; end if;
 select decrypted_secret into credential from vault.decrypted_secrets where name='idt_job';
 if credential is null then raise exception 'Missing worker authentication'; end if;
 target:='https://kpuzcbwuhvngebbixgbc.supabase.co/functions/v1/history-worker';
 perform net.http_post(url:=target,headers:=jsonb_build_object('Content-Type','application/json','x-job',credential),
   body:='{"op":"run"}'::jsonb,timeout_milliseconds:=115000);
end $$;
revoke all on function idt_cloud.tick() from public,anon,authenticated;
select cron.schedule('signalsafe-idt-v1','*/5 * * * *','select idt_cloud.tick()');
select cron.schedule('signalsafe-idt-log-retention','23 3 * * *',
  $task$delete from cron.job_run_details where jobid in
   (select jobid from cron.job where jobname like 'signalsafe-idt-%') and start_time<now()-interval '7 days'$task$);
commit;
