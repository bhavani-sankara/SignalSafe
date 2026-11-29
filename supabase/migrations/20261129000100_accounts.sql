-- Signal Safe · accounts and personal data
--
-- Everything in this file belongs to one user and is private to them:
-- profile, saved places, trips, recent searches, emergency contacts.
-- Row Level Security (RLS) makes Postgres itself refuse any row that isn't
-- yours, so the app can talk to the database directly and stay safe.

create extension if not exists postgis with schema extensions;

-- ---------------------------------------------------------------------------
-- Shared helpers
-- ---------------------------------------------------------------------------

-- The four networks the app knows about. A domain is a reusable column type
-- with a built-in check, so a typo like 'Jio ' can never be stored.
create domain public.operator as text
  check (value in ('jio', 'airtel', 'vi', 'bsnl'));

create or replace function public.touch_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- ---------------------------------------------------------------------------
-- profiles: one row per user, created automatically at sign-up
-- ---------------------------------------------------------------------------

create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  name text not null default '' check (char_length(name) <= 80),
  handle text not null default '' check (char_length(handle) <= 80),
  preferred_operator public.operator not null default 'jio',
  dark_mode boolean not null default false,
  notify_prefs jsonb not null default
    '{"blackspots": true, "lossRestore": true, "recovery": true, "safety": true}',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create trigger profiles_touch
  before update on public.profiles
  for each row execute function public.touch_updated_at();

-- New sign-up → empty profile, named from Google/email metadata if present.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, name)
  values (
    new.id,
    left(coalesce(
      new.raw_user_meta_data ->> 'full_name',
      new.raw_user_meta_data ->> 'name',
      ''
    ), 80)
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------------------
-- saved_places: Home, Work, favourites
-- ---------------------------------------------------------------------------

create table public.saved_places (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid()
    references auth.users (id) on delete cascade,
  list_type text not null default 'favourite'
    check (list_type in ('home', 'work', 'favourite')),
  custom_name text check (char_length(custom_name) <= 60),
  name text not null check (char_length(name) between 1 and 120),
  location extensions.geography (point, 4326) not null,
  -- Plain numbers for the app (the API returns geography as binary).
  lat double precision generated always as (extensions.st_y(location::extensions.geometry)) stored,
  lng double precision generated always as (extensions.st_x(location::extensions.geometry)) stored,
  created_at timestamptz not null default now()
);

create index saved_places_user_idx on public.saved_places (user_id);
-- Only one Home and one Work per person.
create unique index saved_places_one_home_work
  on public.saved_places (user_id, list_type)
  where list_type in ('home', 'work');

-- ---------------------------------------------------------------------------
-- trips: saved journeys and recent trips
-- ---------------------------------------------------------------------------

create table public.trips (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid()
    references auth.users (id) on delete cascade,
  name text not null check (char_length(name) between 1 and 120),
  kind text not null default 'saved' check (kind in ('saved', 'recent')),
  origin_name text not null,
  origin extensions.geography (point, 4326) not null,
  destination_name text not null,
  destination extensions.geography (point, 4326) not null,
  -- Plain numbers for the app (the API returns geography as binary).
  origin_lat double precision generated always as (extensions.st_y(origin::extensions.geometry)) stored,
  origin_lng double precision generated always as (extensions.st_x(origin::extensions.geometry)) stored,
  destination_lat double precision generated always as (extensions.st_y(destination::extensions.geometry)) stored,
  destination_lng double precision generated always as (extensions.st_x(destination::extensions.geometry)) stored,
  -- Which route was picked. Free text for now ('nh765'); later the routing
  -- service's id. The snapshot keeps the line + summary so a saved trip
  -- still opens offline and after the route data changes.
  route_id text,
  route_snapshot jsonb,
  offline_prepared boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index trips_user_idx on public.trips (user_id, created_at desc);

create trigger trips_touch
  before update on public.trips
  for each row execute function public.touch_updated_at();

-- ---------------------------------------------------------------------------
-- recent_searches: what you typed in "Where to?", newest first, max 20
-- ---------------------------------------------------------------------------

create table public.recent_searches (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid()
    references auth.users (id) on delete cascade,
  query text not null check (char_length(query) between 1 and 120),
  searched_at timestamptz not null default now()
);

-- Same search twice → one row (case-insensitive); the app upserts on this.
create unique index recent_searches_unique
  on public.recent_searches (user_id, lower(query));

-- Keep only the 20 newest per user.
create or replace function public.trim_recent_searches()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  delete from public.recent_searches
  where user_id = new.user_id
    and id in (
      select id from public.recent_searches
      where user_id = new.user_id
      order by searched_at desc
      offset 20
    );
  return null;
end;
$$;

create trigger recent_searches_trim
  after insert or update on public.recent_searches
  for each row execute function public.trim_recent_searches();

-- Record a search: insert, or bump an existing one to the top.
create or replace function public.record_search(search_query text)
returns void
language sql
security invoker
set search_path = public
as $$
  insert into public.recent_searches (query)
  values (btrim(search_query))
  on conflict (user_id, lower(query))
  do update set searched_at = now(), query = excluded.query;
$$;

-- ---------------------------------------------------------------------------
-- emergency_contacts: backup copy of the phone's SOS contacts
-- (SOS itself always works from the phone, never through the backend)
-- ---------------------------------------------------------------------------

create table public.emergency_contacts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid()
    references auth.users (id) on delete cascade,
  name text not null check (char_length(name) between 1 and 80),
  phone text not null check (phone ~ '^\+?[0-9 ()-]{3,20}$'),
  preferred boolean not null default false,
  created_at timestamptz not null default now()
);

create index emergency_contacts_user_idx on public.emergency_contacts (user_id);
-- At most one preferred contact per person.
create unique index emergency_contacts_one_preferred
  on public.emergency_contacts (user_id)
  where preferred;

-- ---------------------------------------------------------------------------
-- Row Level Security: owner only, everywhere in this file
-- ---------------------------------------------------------------------------

alter table public.profiles enable row level security;
alter table public.saved_places enable row level security;
alter table public.trips enable row level security;
alter table public.recent_searches enable row level security;
alter table public.emergency_contacts enable row level security;

-- `(select auth.uid())` is evaluated once per query instead of once per row.
create policy "own profile: read" on public.profiles
  for select to authenticated using (id = (select auth.uid()));
create policy "own profile: update" on public.profiles
  for update to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()));

create policy "own saved places" on public.saved_places
  for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

create policy "own trips" on public.trips
  for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

create policy "own recent searches" on public.recent_searches
  for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

create policy "own emergency contacts" on public.emergency_contacts
  for all to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

-- Signed-out visitors (the `anon` role) get nothing from these tables.
revoke all on public.profiles, public.saved_places, public.trips,
  public.recent_searches, public.emergency_contacts from anon;
-- The profile row is made by the sign-up trigger; the app only edits it.
revoke insert, delete on public.profiles from authenticated;

-- ---------------------------------------------------------------------------
-- Delete my account: removes the login and, via cascades, all personal rows.
-- Community reports stay but lose their author (see community migration).
-- ---------------------------------------------------------------------------

create or replace function public.delete_my_account()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  me uuid := auth.uid();
begin
  if me is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;
  delete from auth.users where id = me;
end;
$$;

revoke execute on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;
revoke execute on function public.record_search(text) from public, anon;
grant execute on function public.record_search(text) to authenticated;
