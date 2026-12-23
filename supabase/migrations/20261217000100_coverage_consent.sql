-- Account-bound consent for encrypted Android drives. No direct client table access.
create schema if not exists coverage_private;
revoke all on schema coverage_private from public, anon, authenticated;

create table if not exists coverage_private.grants (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete cascade,
  device_hash text unique not null check (device_hash ~ '^[a-f0-9]{64}$'),
  notice text not null,
  granted_at timestamptz not null default now(),
  uploads_enabled boolean not null default true,
  quota_day date not null default current_date,
  uploads integer not null default 0
);
create index if not exists coverage_grant_owner on coverage_private.grants(owner_id);
create table if not exists coverage_private.packets (
  id uuid primary key default gen_random_uuid(),
  grant_id uuid not null references coverage_private.grants(id) on delete cascade,
  trip uuid not null,
  body text not null check (length(body) between 400 and 1400000),
  sent_at timestamptz not null default now(),
  unique(grant_id,trip)
);
create index if not exists coverage_packet_time on coverage_private.packets(sent_at);
alter table coverage_private.grants enable row level security;
alter table coverage_private.packets enable row level security;
revoke all on all tables in schema coverage_private from public,anon,authenticated;

create or replace function public.coverage_consent(action text, device text default '', notice_version text default '')
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  account uuid := auth.uid();
  count_grants int;
begin
  if account is null or not exists(select 1 from auth.users u where u.id=account
      and not coalesce(u.is_anonymous,false) and u.confirmed_at is not null) then
    raise exception 'Sign in with a confirmed account';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(account::text,0));
  if action='enable' then
    if device is null or device !~ '^[a-f0-9]{64}$' or notice_version is distinct from 'india-v1' then
      raise exception 'Invalid consent version or device';
    end if;
    if (select count(*) from coverage_private.grants where owner_id=account and uploads_enabled)>=30
      and not exists(select 1 from coverage_private.grants where device_hash=device and owner_id=account) then
      raise exception 'Device limit reached';
    end if;
    insert into coverage_private.grants(owner_id,device_hash,notice)
      values(account,device,notice_version)
      on conflict (device_hash) do nothing;
    if not exists(select 1 from coverage_private.grants where device_hash=device and owner_id=account and uploads_enabled) then
      raise exception 'Invalid grant';
    end if;
  elsif action='withdraw' then
    delete from coverage_private.grants where owner_id=account;
  elsif action='pause' then
    update coverage_private.grants set uploads_enabled=false where owner_id=account and device_hash=device;
  elsif action is distinct from 'status' then
    raise exception 'Unknown action';
  end if;
  select count(*) into count_grants from coverage_private.grants where owner_id=account;
  return jsonb_build_object('grants',count_grants,'enabled',exists(
    select 1 from coverage_private.grants where owner_id=account and device_hash=device
    and uploads_enabled and notice='india-v1'));
end $$;
revoke all on function public.coverage_consent(text,text,text) from public,anon;
grant execute on function public.coverage_consent(text,text,text) to authenticated;

-- Only the relay may call this function. It supplies a SHA-256 digest of
-- the write credential. Reader operations never return an account identifier.
create or replace function public.coverage_relay(op text, arg jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  g coverage_private.grants%rowtype;
  added int;
begin
  if op='put' then
    select * into g from coverage_private.grants
      where device_hash=arg->>'hash' and uploads_enabled and notice='india-v1' for update;
    if not found then return '{"denied":true}'::jsonb; end if;
    if g.quota_day=current_date and g.uploads>=24 then return '{"limited":true}'::jsonb; end if;
    insert into coverage_private.packets(grant_id,trip,body)
      values(g.id,(arg->>'trip')::uuid,arg->>'body') on conflict(grant_id,trip) do nothing;
    get diagnostics added=row_count;
    update coverage_private.grants set uploads=(case when quota_day=current_date then uploads else 0 end)+added,
      quota_day=current_date where id=g.id;
    return jsonb_build_object('trip',arg->>'trip');
  elsif op='list' then
    return coalesce((select jsonb_agg(x) from (select id,grant_id,trip from coverage_private.packets
      order by sent_at limit 50) x),'[]'::jsonb);
  elsif op='get' then
    return coalesce((select jsonb_build_object('body',body) from coverage_private.packets
      where id=(arg->>'id')::uuid),'{}'::jsonb);
  elsif op='ack' then
    delete from coverage_private.packets where id=(arg->>'id')::uuid;
    return '{}'::jsonb;
  elsif op='revoked' then
    return coalesce((select jsonb_agg(id) from jsonb_array_elements_text(arg->'ids') q(id)
      where not exists(select 1 from coverage_private.grants g2 where g2.id=q.id::uuid)),'[]'::jsonb);
  end if;
  raise exception 'Invalid operation';
end $$;
revoke all on function public.coverage_relay(text,jsonb) from public,anon,authenticated;
grant execute on function public.coverage_relay(text,jsonb) to service_role;
