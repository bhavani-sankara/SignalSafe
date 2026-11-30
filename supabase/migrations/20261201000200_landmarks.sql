-- "Near X" descriptions for SOS messages and reports.
--
-- Raw coordinates like 16.0732, 78.8681 mean nothing to a worried parent or
-- a police control room. "400 m N of Sri Bhramaramba temple" does. This adds
-- well-known places (temples, schools, bus stops, villages…) to the pois
-- table and a function that picks the best one to describe a spot.
--
-- Landmarks are imported from OpenStreetMap by tool/import_osm_pois.py.
-- Nothing calls Google or Nominatim live.

-- More kinds of place. Help points keep their kinds; landmarks are new.
alter table public.pois drop constraint pois_kind_check;
alter table public.pois add constraint pois_kind_check check (kind in (
  -- help points
  'hospital', 'police', 'fuel', 'recovery', 'hotel', 'restaurant', 'atm',
  'mechanic', 'pharmacy',
  -- landmarks
  'place_of_worship', 'school', 'college', 'bus_stop', 'railway_station',
  'village', 'town', 'city', 'shop', 'landmark'
));

-- How well known a place is, 0 (barely) to 3 (everyone knows it). A bus stop
-- or a temple beats a random shop at the same distance.
alter table public.pois add column notable smallint not null default 1
  check (notable between 0 and 3);

create index pois_notable_idx on public.pois (notable) where notable >= 2;

-- Compass word for a bearing in degrees (0 = north, clockwise).
create or replace function public.compass(degrees double precision)
returns text
language sql
immutable
as $$
  select (array['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'])
    [(floor(((degrees::numeric % 360 + 360) % 360 + 22.5) / 45)::int % 8) + 1];
$$;

-- "400 m", "1.2 km", "12 km": rounded the way people say distances.
create or replace function public.say_distance(metres double precision)
returns text
language sql
immutable
as $$
  select case
    when metres < 1000 then (round(metres / 50) * 50)::int || ' m'
    when metres < 10000 then to_char(round((metres / 1000)::numeric, 1), 'FM990.0') || ' km'
    else round(metres / 1000)::int || ' km'
  end;
$$;

-- The best landmark to describe a spot, and the sentence to use.
--
-- Looks within 1.5 km first; if nothing's there (open highway), falls back
-- to the nearest village or town within 15 km. Better-known places win over
-- closer ones: score = distance ÷ (1 + notable)². A famous temple 300 m
-- away beats a tea stall 40 m away.
create or replace function public.describe_location(
  lat double precision,
  lng double precision
)
returns table (
  description text, -- '400 m NE of Sri Bhramaramba temple'
  landmark text,
  kind text,
  distance_m double precision,
  direction text, -- from the landmark to the spot
  landmark_lat double precision,
  landmark_lng double precision
)
language sql
stable
security invoker
set search_path = public, extensions
as $$
  with here as (
    select st_setsrid(st_makepoint(lng, lat), 4326)::geography as g
  ),
  candidates as (
    select p.*, st_distance(p.location, here.g) as d, here.g as spot
    from public.pois p, here
    where p.kind <> 'recovery'
      and (
        st_dwithin(p.location, here.g, 1500)
        or (p.kind in ('village', 'town', 'city')
            and st_dwithin(p.location, here.g, 15000))
      )
  ),
  best as (
    select *
    from candidates
    -- Something within 1.5 km always beats a far-off village.
    order by (d > 1500), d / power(1 + notable, 2), d
    limit 1
  )
  select
    case
      when b.d < 75 then 'At ' || b.name
      else public.say_distance(b.d) || ' '
        || public.compass(degrees(st_azimuth(b.location, b.spot)))
        || ' of ' || b.name
    end,
    b.name,
    b.kind,
    b.d,
    public.compass(degrees(st_azimuth(b.location, b.spot))),
    st_y(b.location::geometry),
    st_x(b.location::geometry)
  from best b;
$$;

grant execute on function public.describe_location(double precision, double precision)
  to anon, authenticated;
grant execute on function public.compass(double precision) to anon, authenticated;
grant execute on function public.say_distance(double precision) to anon, authenticated;
