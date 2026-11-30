-- Offline pack: everything a trip needs with no signal, in one small reply.
--
-- "Prepare offline" on a trip calls offline_pack(route) while there's still
-- signal. The phone keeps the answer, so in a dead zone it can still show
-- help points along the road and describe where you are for SOS ("400 m NE
-- of …") without asking the server.
--
-- Signal coverage and blackspots join the pack once the signal engine
-- exists; nothing here depends on how signal is worked out.

create or replace function public.offline_pack(
  route jsonb, -- GeoJSON LineString coordinates: [[lng, lat], …]
  corridor_km double precision default 2
)
returns jsonb
language sql
stable
security invoker
set search_path = public, extensions
as $$
  with line as (
    select st_setsrid(st_geomfromgeojson(
      jsonb_build_object('type', 'LineString', 'coordinates', route)::text), 4326) as g
  ),
  help as (
    select p.id, p.kind, p.name, p.subtitle,
      round(st_y(p.location::geometry)::numeric, 5) as lat,
      round(st_x(p.location::geometry)::numeric, 5) as lng,
      round(st_linelocatepoint(line.g, p.location::geometry)::numeric, 4) as along,
      p.details
    from public.pois p, line
    where p.kind in ('hospital', 'police', 'fuel', 'recovery', 'mechanic', 'pharmacy')
      -- Help a little further off the road still counts.
      and st_dwithin(p.location, line.g::geography, least(corridor_km * 5, 25) * 1000)
    order by along
    limit 300
  ),
  marks as (
    select p.name, p.kind, p.notable,
      round(st_y(p.location::geometry)::numeric, 5) as lat,
      round(st_x(p.location::geometry)::numeric, 5) as lng
    from public.pois p, line
    where p.kind not in ('hospital', 'police', 'fuel', 'recovery', 'mechanic', 'pharmacy',
                         'hotel', 'restaurant', 'atm')
      and p.notable >= 1
      and (
        st_dwithin(p.location, line.g::geography, least(corridor_km, 5) * 1000)
        or (p.kind in ('village', 'town', 'city')
            and st_dwithin(p.location, line.g::geography, 15000))
      )
    order by p.notable desc, st_distance(p.location, line.g::geography)
    limit 2000
  ),
  recent as (
    select r.id, r.level, r.operator, r.tech, r.comment,
      round(r.lat::numeric, 5) as lat, round(r.lng::numeric, 5) as lng,
      r.created_at
    from public.reports r, line
    where not r.hidden
      and r.created_at > now() - interval '30 days'
      and st_dwithin(r.location, line.g::geography, least(corridor_km, 5) * 1000)
    order by r.created_at desc
    limit 300
  )
  select jsonb_build_object(
    'version', 1,
    'made_at', now(),
    'help', coalesce((select jsonb_agg(to_jsonb(h) order by h.along) from help h), '[]'),
    -- Landmarks as compact rows [name, kind, notable, lat, lng]: there can
    -- be a lot of them and every byte counts on one bar of signal.
    'landmarks', coalesce((select jsonb_agg(jsonb_build_array(m.name, m.kind, m.notable, m.lat, m.lng))
                           from marks m), '[]'),
    'reports', coalesce((select jsonb_agg(to_jsonb(x)) from recent x), '[]')
  );
$$;

grant execute on function public.offline_pack(jsonb, double precision) to anon, authenticated;
