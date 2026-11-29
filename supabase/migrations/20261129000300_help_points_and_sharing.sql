-- Signal Safe · help points and live trip sharing
--
-- pois: hospitals, police, fuel, recovery points (places where signal comes
-- back), and a few traveller stops. Public, read-only for the app; filled
-- from the OSM extract by a script with the service key.
--
-- live_shares: a temporary "follow my trip" link. The owner keeps it
-- updated; anyone holding the token can read the last position until it
-- expires. Nice-to-have on top of SOS, which never needs the backend.

create table public.pois (
  id text primary key, -- 'osm:node/123' for imported ones, short ids for seeds
  kind text not null check (kind in (
    'hospital', 'police', 'fuel', 'recovery', 'hotel', 'restaurant', 'atm'
  )),
  name text not null,
  subtitle text not null default '',
  location extensions.geography (point, 4326) not null,
  -- Plain numbers for the app (the API returns geography as binary).
  lat double precision generated always as (extensions.st_y(location::extensions.geometry)) stored,
  lng double precision generated always as (extensions.st_x(location::extensions.geometry)) stored,
  source text not null default 'seed' check (source in ('seed', 'osm', 'manual')),
  details jsonb not null default '{}', -- phone, opening hours, 24h, …
  updated_at timestamptz not null default now()
);

create index pois_location_idx on public.pois using gist (location);
create index pois_kind_idx on public.pois (kind);

alter table public.pois enable row level security;

create policy "pois: everyone reads" on public.pois
  for select to anon, authenticated using (true);
-- No insert/update/delete policies → only the service role (scripts) writes.
revoke insert, update, delete on public.pois from anon, authenticated;

-- Nearest help points to a spot, closest first.
create or replace function public.nearest_pois(
  lat double precision,
  lng double precision,
  kinds text[] default null,
  max_km double precision default 25,
  max_rows integer default 10
)
returns table (
  id text,
  kind text,
  name text,
  subtitle text,
  lat double precision,
  lng double precision,
  distance_m double precision,
  details jsonb
)
language sql
stable
security invoker
set search_path = public, extensions
as $$
  with here as (
    select st_setsrid(st_makepoint(lng, lat), 4326)::geography as g
  )
  select
    p.id, p.kind, p.name, p.subtitle,
    st_y(p.location::geometry), st_x(p.location::geometry),
    st_distance(p.location, here.g),
    p.details
  from public.pois p, here
  where (kinds is null or p.kind = any (kinds))
    and st_dwithin(p.location, here.g, least(max_km, 200) * 1000)
  order by p.location <-> here.g
  limit least(greatest(max_rows, 1), 50);
$$;

-- Help points within a corridor around a route line, in driving order.
-- `route` is GeoJSON LineString coordinates: [[lng, lat], [lng, lat], …].
create or replace function public.pois_along_route(
  route jsonb,
  kinds text[] default null,
  corridor_km double precision default 5,
  max_rows integer default 50
)
returns table (
  id text,
  kind text,
  name text,
  subtitle text,
  lat double precision,
  lng double precision,
  distance_m double precision, -- from the road
  along_fraction double precision, -- 0 = start of route, 1 = end
  details jsonb
)
language sql
stable
security invoker
set search_path = public, extensions
as $$
  with line as (
    select st_setsrid(
      st_geomfromgeojson(
        jsonb_build_object('type', 'LineString', 'coordinates', route)::text
      ),
      4326
    ) as g
  )
  select
    p.id, p.kind, p.name, p.subtitle,
    st_y(p.location::geometry), st_x(p.location::geometry),
    st_distance(p.location, line.g::geography),
    st_linelocatepoint(line.g, p.location::geometry),
    p.details
  from public.pois p, line
  where (kinds is null or p.kind = any (kinds))
    and st_dwithin(p.location, line.g::geography, least(corridor_km, 50) * 1000)
  order by 8
  limit least(greatest(max_rows, 1), 200);
$$;

grant execute on function public.nearest_pois(
  double precision, double precision, text[], double precision, integer
) to anon, authenticated;
grant execute on function public.pois_along_route(
  jsonb, text[], double precision, integer
) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- live_shares
-- ---------------------------------------------------------------------------

create table public.live_shares (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid()
    references auth.users (id) on delete cascade,
  -- 32 hex characters, unguessable; this is what goes in the shared link.
  token text not null unique
    default replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
  trip_id uuid references public.trips (id) on delete set null,
  destination_name text not null default '',
  last_location extensions.geography (point, 4326),
  last_seen_at timestamptz,
  expires_at timestamptz not null default now() + interval '8 hours',
  created_at timestamptz not null default now(),
  -- A link lives at most a day.
  check (expires_at <= created_at + interval '24 hours')
);

create index live_shares_user_idx on public.live_shares (user_id);

alter table public.live_shares enable row level security;

create policy "own live shares" on public.live_shares
  for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

revoke all on public.live_shares from anon;

-- What someone with the link sees: first name, where you were, and when.
-- Expired or unknown tokens return nothing.
create or replace function public.get_live_share(share_token text)
returns table (
  first_name text,
  destination_name text,
  lat double precision,
  lng double precision,
  last_seen_at timestamptz,
  expires_at timestamptz
)
language sql
stable
security definer
set search_path = public, extensions
as $$
  select
    split_part(coalesce(nullif(p.name, ''), 'A Signal Safe user'), ' ', 1),
    s.destination_name,
    st_y(s.last_location::geometry),
    st_x(s.last_location::geometry),
    s.last_seen_at,
    s.expires_at
  from public.live_shares s
  left join public.profiles p on p.id = s.user_id
  where s.token = share_token
    and s.expires_at > now();
$$;

revoke execute on function public.get_live_share(text) from public;
grant execute on function public.get_live_share(text) to anon, authenticated;
