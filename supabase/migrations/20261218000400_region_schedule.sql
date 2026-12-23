begin;
create or replace function idt_cloud.region_tick() returns void
language plpgsql set search_path=pg_catalog,idt_cloud as $$
begin
 if not exists(select from regions where revision>built and next_run<=now())
   or pg_database_size(current_database())>=340000000
   or (select coalesce(sum((metadata->>'size')::bigint),0) from storage.objects)>=740000000
   then return; end if;
 perform net.http_post(
   url:='https://kpuzcbwuhvngebbixgbc.supabase.co/functions/v1/history-regions',
   headers:=jsonb_build_object('x-job',(select decrypted_secret from vault.decrypted_secrets where name='idt_job'),
    'Content-Type','application/json'),body:='{}'::jsonb,timeout_milliseconds:=50000);
end $$;
revoke all on function idt_cloud.region_tick() from public,anon,authenticated;
select cron.schedule('signalsafe-idt-regions','*/3 * * * *','select idt_cloud.region_tick()');
commit;
