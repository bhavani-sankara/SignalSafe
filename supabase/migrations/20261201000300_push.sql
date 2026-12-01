-- Push notifications, groundwork.
--
-- device_tokens: which phones to send a push to. The app registers its
-- Firebase Cloud Messaging token after sign-in.
--
-- who_to_alert_for_report: when someone reports weak or no signal, the
-- people with a saved trip passing near it (and blackspot alerts switched on)
-- get a heads-up. The push-report-alert function sends the actual messages.

create table public.device_tokens (
  token text primary key check (char_length(token) between 20 and 4096),
  user_id uuid not null default auth.uid()
    references auth.users (id) on delete cascade,
  platform text not null check (platform in ('android', 'ios', 'web')),
  updated_at timestamptz not null default now()
);

create index device_tokens_user_idx on public.device_tokens (user_id);

alter table public.device_tokens enable row level security;

create policy "own devices" on public.device_tokens
  for select to authenticated
  using (user_id = (select auth.uid()));

revoke insert, update, delete on public.device_tokens from anon, authenticated;
revoke all on public.device_tokens from anon;

-- Register this phone for the signed-in person. A phone that changes hands
-- (sign out, someone else signs in) moves to the new person, so pushes for
-- the old account stop arriving on it.
create or replace function public.register_device(device_token text, device_platform text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then
    raise exception 'Sign in first' using errcode = '42501';
  end if;
  insert into public.device_tokens (token, user_id, platform, updated_at)
  values (device_token, auth.uid(), device_platform, now())
  on conflict (token) do update
    set user_id = excluded.user_id,
        platform = excluded.platform,
        updated_at = now();
end;
$$;

-- Sign-out: stop pushes to this phone. Only removes your own token.
create or replace function public.unregister_device(device_token text)
returns void
language sql
security definer
set search_path = public
as $$
  delete from public.device_tokens
  where token = device_token and user_id = auth.uid();
$$;

revoke execute on function public.register_device(text, text) from public;
revoke execute on function public.unregister_device(text) from public;
grant execute on function public.register_device(text, text) to authenticated;
grant execute on function public.unregister_device(text) to authenticated;

-- Who should hear about a new weak / no-signal report: owners of saved trips
-- whose route passes within 3 km of it, who have blackspot alerts on, except
-- the reporter. Uses the trip's saved route line when it has one
-- (route_snapshot.line, GeoJSON [[lng, lat], …]), otherwise the straight
-- line from start to destination.
-- Server only: the push function calls it with the secret key.
create or replace function public.who_to_alert_for_report(report uuid)
returns table (user_id uuid, token text, platform text, trip_name text)
language sql
stable
security definer
set search_path = public, extensions
as $$
  with r as (
    select * from public.reports
    where id = report and level in ('weak', 'none') and not hidden
  ),
  trip_lines as (
    select
      t.user_id,
      t.name,
      case
        when jsonb_typeof(t.route_snapshot -> 'line') = 'array'
          and jsonb_array_length(t.route_snapshot -> 'line') >= 2
        then st_setsrid(st_geomfromgeojson(jsonb_build_object(
          'type', 'LineString', 'coordinates', t.route_snapshot -> 'line')::text), 4326)
        else st_makeline(t.origin::geometry, t.destination::geometry)
      end as line
    from public.trips t
    where t.kind = 'saved'
  ),
  near as (
    select distinct on (tl.user_id) tl.user_id, tl.name
    from trip_lines tl, r
    where st_dwithin(tl.line::geography, r.location, 3000)
      and tl.user_id is distinct from r.user_id
    order by tl.user_id, tl.name
  )
  select n.user_id, d.token, d.platform, n.name
  from near n
  join public.profiles p on p.id = n.user_id
  join public.device_tokens d on d.user_id = n.user_id
  where coalesce((p.notify_prefs ->> 'blackspots')::boolean, true);
$$;

revoke execute on function public.who_to_alert_for_report(uuid) from public, anon, authenticated;
