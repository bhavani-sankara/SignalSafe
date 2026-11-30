-- Signal coverage, version 1. ONE POSSIBLE APPROACH, NOT A DECISION.
--
-- How SignalSafe should work out signal is still open (rules, towers and
-- terrain, crowdsourcing, or a mix). This migration is a working starting
-- point that blends three sources, so the team has something real to
-- compare against. Drop it and nothing else breaks: the app only reads
-- signal through lib/signal/signal_provider.dart, and it uses this data
-- only when built with --dart-define=SIGNAL_SOURCE=coverage.
--
-- The map is cut into squares (geohash, 6 characters: about 1.2 km x 0.6 km).
-- For each square and network we keep a score from 0 (no signal) to 1
-- (strong), blended from:
--   * towers    cell towers (OpenCellID import): near a tower = likely signal
--   * reports   what people reported in the app, last 30 days
--   * samples   signal strength readings phones sent in (opt-in), last 60 days
-- Readings beat reports, and reports beat tower guesses, as more of them come
-- in. Each square also gets a confidence, so the app can say "not sure".

-- ---------------------------------------------------------------------------
-- Network families
-- ---------------------------------------------------------------------------

-- Towers and phones report MCC-MNC codes; older reports use names like
-- 'jio'. Coverage is kept per family so both meet. Known Indian codes map to
-- the four names; any other code is its own family. This is a starter list.
create or replace function public.network_family(op text)
returns text
language sql
immutable
as $$
  select case
    when op in ('jio', 'airtel', 'vi', 'bsnl') then op
    when op = '405-840' or op ~ '^405-(85[4-9]|86[0-9]|87[0-4])$' then 'jio'
    when op ~ '^404-(02|03|10|16|31|40|45|49|70|9[0-8])$'
      or op ~ '^405-5[1-6]$' then 'airtel'
    when op ~ '^404-(01|05|11|13|15|20|22|27|43|46|60|84|86|88)$'
      or op ~ '^405-(66|67|75[0-6])$' then 'vi'
    when op ~ '^404-(34|38|51|53|54|55|57|58|59|62|64|66|7[1-9]|80|81)$' then 'bsnl'
    else op
  end;
$$;

-- ---------------------------------------------------------------------------
-- Sources
-- ---------------------------------------------------------------------------

create table public.towers (
  id bigint generated always as identity primary key,
  radio text not null check (radio in ('GSM', 'UMTS', 'CDMA', 'LTE', 'NR')),
  operator public.operator not null,
  area integer not null,
  cell bigint not null,
  location extensions.geography (point, 4326) not null,
  -- How far OpenCellID saw this cell reach, in metres.
  range_m integer not null default 2000 check (range_m between 50 and 100000),
  samples integer not null default 1,
  updated_at timestamptz not null default now(),
  source text not null default 'opencellid',
  unique (radio, operator, area, cell)
);
create index towers_location_idx on public.towers using gist (location);

-- Readings phones send in. The app rounds the position to ~100 m before
-- sending, and nobody can read these back, not even the sender: only the
-- blended coverage is public.
create table public.signal_samples (
  id bigint generated always as identity primary key,
  user_id uuid default auth.uid() references auth.users (id) on delete cascade,
  location extensions.geography (point, 4326) not null,
  operator public.operator not null,
  tech text not null check (tech in ('2G', '3G', '4G', '5G')),
  dbm smallint not null check (dbm between -150 and -30),
  created_at timestamptz not null default now()
);
create index signal_samples_location_idx
  on public.signal_samples using gist (location);
create index signal_samples_created_idx on public.signal_samples (created_at);

-- At most 600 readings per person per hour (one every 6 seconds).
create or replace function public.limit_sample_rate()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.user_id is not null and (
    select count(*) from public.signal_samples
    where user_id = new.user_id
      and created_at > now() - interval '1 hour'
  ) >= 600 then
    raise exception 'Too many signal readings in the last hour.'
      using errcode = 'P0001';
  end if;
  return new;
end;
$$;

create trigger signal_samples_rate_limit
  before insert on public.signal_samples
  for each row execute function public.limit_sample_rate();

-- ---------------------------------------------------------------------------
-- Scores
-- ---------------------------------------------------------------------------

-- dBm to 0..1. Rough, widely used bands; 2G/3G phones read stronger for the
-- same usefulness, so they're shifted 10 dB.
create or replace function public.dbm_score(dbm integer, tech text)
returns real
language sql
immutable
as $$
  select greatest(0, least(1,
    ((dbm + case when tech in ('2G', '3G') then -10 else 0 end) + 120)::real / 35
  ))::real;
$$;

create or replace function public.level_score(level text)
returns real
language sql
immutable
as $$
  select case level
    when 'good' then 1.0 when 'moderate' then 0.66
    when 'weak' then 0.33 else 0.0 end::real;
$$;

create or replace function public.score_level(score real)
returns text
language sql
immutable
as $$
  select case
    when score >= 0.75 then 'good' when score >= 0.5 then 'moderate'
    when score >= 0.25 then 'weak' else 'none' end;
$$;

-- ---------------------------------------------------------------------------
-- Blended coverage
-- ---------------------------------------------------------------------------

create table public.coverage_cells (
  cell text not null check (char_length(cell) = 6),
  family text not null,
  score real not null check (score between 0 and 1),
  confidence real not null check (confidence between 0 and 1),
  towers_n integer not null default 0,
  reports_n integer not null default 0,
  samples_n integer not null default 0,
  updated_at timestamptz not null default now(),
  primary key (cell, family)
);

-- Rebuilds the squares inside a box (west, south, east, north in degrees).
-- Run it after an import, or nightly for busy areas. Returns squares written.
create or replace function public.rebuild_coverage(
  west double precision,
  south double precision,
  east double precision,
  north double precision
)
returns integer
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  written integer;
begin
  if (east - west) * (north - south) > 4 then
    raise exception 'Box too big: rebuild at most 4 square degrees at a time.';
  end if;

  with
  -- Centres of the geohash-6 squares in the box.
  centres as (
    select distinct st_geohash(
      st_setsrid(st_makepoint(x::double precision, y::double precision), 4326), 6) as cell
    from generate_series(west::numeric, east::numeric + 0.0054, 0.0054) as x,
         generate_series(south::numeric, north::numeric + 0.0027, 0.0027) as y
  ),
  sq as (
    select cell,
      st_pointfromgeohash(cell)::geography as centre
    from centres
  ),
  -- Best tower guess per square and family: 1 next to a tower, falling to 0
  -- at 1.5x its seen range.
  tower_part as (
    select sq.cell, network_family(t.operator) as family,
      max(greatest(0, 1 - st_distance(sq.centre, t.location)
        / (t.range_m * 1.5)))::real as score,
      count(*)::int as n
    from sq
    join towers t on st_dwithin(sq.centre, t.location, least(t.range_m * 1.5, 15000))
    group by 1, 2
  ),
  report_part as (
    select sq.cell, network_family(r.operator) as family,
      avg(level_score(r.level))::real as score,
      count(*)::int as n
    from sq
    join reports r on st_dwithin(sq.centre, r.location, 1000)
    where not r.hidden and r.created_at > now() - interval '30 days'
    group by 1, 2
  ),
  sample_part as (
    select st_geohash(s.location::geometry, 6) as cell,
      network_family(s.operator) as family,
      avg(dbm_score(s.dbm, s.tech))::real as score,
      count(*)::int as n
    from signal_samples s
    where s.created_at > now() - interval '60 days'
      and st_intersects(s.location,
        st_makeenvelope(west, south, east, north, 4326)::geography)
    group by 1, 2
  ),
  keys as (
    select cell, family from tower_part
    union select cell, family from report_part
    union select cell, family from sample_part
  ),
  blended as (
    select k.cell, k.family,
      coalesce(t.score, 0) as ts, coalesce(t.n, 0) as tn,
      coalesce(r.score, 0) as rs, coalesce(r.n, 0) as rn,
      coalesce(s.score, 0) as ss, coalesce(s.n, 0) as sn,
      -- Weights: a tower guess counts as 1; each report 0.6 (up to 5);
      -- each reading 0.5 (up to 20). Real readings soon outweigh guesses.
      case when t.n is null then 0 else 1 end::real as tw,
      (least(coalesce(r.n, 0), 5) * 0.6)::real as rw,
      (least(coalesce(s.n, 0), 20) * 0.5)::real as sw
    from keys k
    left join tower_part t using (cell, family)
    left join report_part r using (cell, family)
    left join sample_part s using (cell, family)
  )
  insert into coverage_cells as c
    (cell, family, score, confidence, towers_n, reports_n, samples_n, updated_at)
  select cell, family,
    ((ts * tw + rs * rw + ss * sw) / nullif(tw + rw + sw, 0))::real,
    (1 - 1 / (1 + tw + rw + sw))::real,
    tn, rn, sn, now()
  from blended
  where tw + rw + sw > 0
  on conflict (cell, family) do update set
    score = excluded.score,
    confidence = excluded.confidence,
    towers_n = excluded.towers_n,
    reports_n = excluded.reports_n,
    samples_n = excluded.samples_n,
    updated_at = excluded.updated_at;

  get diagnostics written = row_count;
  return written;
end;
$$;

-- Coverage at each point of a route: [[lat, lng], ...] in, one row per
-- point and family out, with a level and how sure we are. Points with no
-- data have no rows: the app shows those as unknown, not as "none".
create or replace function public.coverage_along(route jsonb)
returns table (idx integer, family text, level text, score real, confidence real)
language sql
stable
security definer
set search_path = public, extensions
as $$
  with pts as (
    select (ord - 1)::int as idx,
      st_geohash(st_setsrid(st_makepoint(
        (p ->> 1)::double precision, (p ->> 0)::double precision), 4326), 6) as cell
    from jsonb_array_elements(route) with ordinality as e(p, ord)
    limit 2000
  )
  select pts.idx, c.family, score_level(c.score), c.score, c.confidence
  from pts join coverage_cells c on c.cell = pts.cell
  order by pts.idx, c.family;
$$;

-- ---------------------------------------------------------------------------
-- Who may do what
-- ---------------------------------------------------------------------------

alter table public.towers enable row level security;
alter table public.signal_samples enable row level security;
alter table public.coverage_cells enable row level security;

create policy "towers: everyone reads" on public.towers
  for select to anon, authenticated using (true);
create policy "coverage: everyone reads" on public.coverage_cells
  for select to anon, authenticated using (true);
create policy "samples: send your own" on public.signal_samples
  for insert to authenticated with check (user_id = (select auth.uid()));
-- No select policy on signal_samples: readings are never readable.

revoke insert, update, delete on public.towers from anon, authenticated;
revoke insert, update, delete on public.coverage_cells from anon, authenticated;
revoke insert, update on public.signal_samples from anon, authenticated;
grant insert (location, operator, tech, dbm)
  on public.signal_samples to authenticated;

revoke execute on function public.rebuild_coverage(
  double precision, double precision, double precision, double precision
) from public, anon, authenticated;
grant execute on function public.coverage_along(jsonb) to anon, authenticated;
