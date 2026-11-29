-- Signal Safe · community reports
--
-- People post what signal is like where they are; others agree, disagree or
-- mark a report outdated. Everyone (even signed out) can read reports;
-- only signed-in users can post or vote. Vote counts are kept by triggers,
-- so nobody can fake "98% agree" from the app.

create table public.reports (
  id uuid primary key default gen_random_uuid(),
  -- Null for seeded/demo reports and for reports whose author deleted
  -- their account (the report stays useful to others).
  user_id uuid default auth.uid()
    references auth.users (id) on delete set null,
  location extensions.geography (point, 4326) not null,
  -- Plain numbers for the app and for live updates (geography is binary).
  lat double precision generated always as (extensions.st_y(location::extensions.geometry)) stored,
  lng double precision generated always as (extensions.st_x(location::extensions.geometry)) stored,
  level text not null check (level in ('good', 'moderate', 'weak', 'none')),
  operator public.operator not null,
  tech text not null check (tech in ('2G', '3G', '4G', '5G')),
  comment text not null default '' check (char_length(comment) <= 280),
  agree_count integer not null default 0,
  disagree_count integer not null default 0,
  outdated_count integer not null default 0,
  hidden boolean not null default false,
  created_at timestamptz not null default now()
);

-- GIST = the spatial index that makes "reports in this box" fast.
create index reports_location_idx on public.reports using gist (location);
create index reports_created_idx on public.reports (created_at desc);
create index reports_user_idx on public.reports (user_id);

create table public.report_votes (
  report_id uuid not null references public.reports (id) on delete cascade,
  user_id uuid not null default auth.uid()
    references auth.users (id) on delete cascade,
  vote text not null check (vote in ('agree', 'disagree', 'outdated')),
  created_at timestamptz not null default now(),
  primary key (report_id, user_id)
);

create index report_votes_user_idx on public.report_votes (user_id);

-- ---------------------------------------------------------------------------
-- Guard rails
-- ---------------------------------------------------------------------------

-- At most 10 reports per person per hour: stops spam without a server.
create or replace function public.limit_report_rate()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.user_id is not null and (
    select count(*) from public.reports
    where user_id = new.user_id
      and created_at > now() - interval '1 hour'
  ) >= 10 then
    raise exception 'Too many reports in the last hour. Try again later.'
      using errcode = 'P0001';
  end if;
  return new;
end;
$$;

create trigger reports_rate_limit
  before insert on public.reports
  for each row execute function public.limit_report_rate();

-- You can't vote on your own report.
create or replace function public.block_self_vote()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if exists (
    select 1 from public.reports
    where id = new.report_id and user_id = new.user_id
  ) then
    raise exception 'You can''t vote on your own report.'
      using errcode = 'P0001';
  end if;
  return new;
end;
$$;

create trigger report_votes_no_self
  before insert or update on public.report_votes
  for each row execute function public.block_self_vote();

-- Recount a report's votes after any vote change, and hide it once enough
-- people say it's outdated (3+ and more than agree).
create or replace function public.recount_report_votes()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  rid uuid := coalesce(new.report_id, old.report_id);
begin
  update public.reports r set
    agree_count = v.agree,
    disagree_count = v.disagree,
    outdated_count = v.outdated,
    hidden = v.outdated >= 3 and v.outdated > v.agree
  from (
    select
      count(*) filter (where vote = 'agree') as agree,
      count(*) filter (where vote = 'disagree') as disagree,
      count(*) filter (where vote = 'outdated') as outdated
    from public.report_votes where report_id = rid
  ) v
  where r.id = rid;
  return null;
end;
$$;

create trigger report_votes_recount
  after insert or update or delete on public.report_votes
  for each row execute function public.recount_report_votes();

-- ---------------------------------------------------------------------------
-- Row Level Security
-- ---------------------------------------------------------------------------

alter table public.reports enable row level security;
alter table public.report_votes enable row level security;

create policy "reports: everyone reads visible ones" on public.reports
  for select to anon, authenticated
  using (not hidden or user_id = (select auth.uid()));

create policy "reports: post as yourself" on public.reports
  for insert to authenticated
  with check (user_id = (select auth.uid()));

create policy "reports: delete your own" on public.reports
  for delete to authenticated
  using (user_id = (select auth.uid()));

-- Column-level grants: the app may only send these fields when posting.
-- Counts, hidden and created_at are the database's job.
revoke insert, update on public.reports from anon, authenticated;
grant insert (location, level, operator, tech, comment)
  on public.reports to authenticated;

create policy "votes: see your own" on public.report_votes
  for select to authenticated using (user_id = (select auth.uid()));
create policy "votes: cast as yourself" on public.report_votes
  for insert to authenticated with check (user_id = (select auth.uid()));
create policy "votes: change your own" on public.report_votes
  for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));
create policy "votes: take back your own" on public.report_votes
  for delete to authenticated using (user_id = (select auth.uid()));

revoke all on public.report_votes from anon;

-- ---------------------------------------------------------------------------
-- reports_in_view: reports inside the map's current box, newest first
-- ---------------------------------------------------------------------------

create or replace function public.reports_in_view(
  min_lng double precision,
  min_lat double precision,
  max_lng double precision,
  max_lat double precision,
  since timestamptz default now() - interval '7 days',
  max_rows integer default 200
)
returns table (
  id uuid,
  lat double precision,
  lng double precision,
  level text,
  operator text,
  tech text,
  comment text,
  created_at timestamptz,
  agree_count integer,
  disagree_count integer,
  agreement double precision,
  my_vote text,
  mine boolean
)
language sql
stable
-- Runs as the owner so signed-out visitors can call it without access to
-- report_votes; the WHERE below applies the same rule as the select policy.
security definer
set search_path = public, extensions
as $$
  select
    r.id,
    r.lat,
    r.lng,
    r.level,
    r.operator,
    r.tech,
    r.comment,
    r.created_at,
    r.agree_count,
    r.disagree_count,
    -- Share of people who agree; 0.5 when nobody has voted yet.
    case when r.agree_count + r.disagree_count = 0 then 0.5
         else r.agree_count::double precision
              / (r.agree_count + r.disagree_count)
    end,
    v.vote,
    coalesce(r.user_id = auth.uid(), false)
  from public.reports r
  left join public.report_votes v
    on v.report_id = r.id and v.user_id = auth.uid()
  where (not r.hidden or r.user_id = auth.uid())
    and r.location && st_makeenvelope(min_lng, min_lat, max_lng, max_lat, 4326)::geography
    and r.created_at >= since
  order by r.created_at desc
  limit least(greatest(max_rows, 1), 500);
$$;

grant execute on function public.reports_in_view(
  double precision, double precision, double precision, double precision,
  timestamptz, integer
) to anon, authenticated;

-- Live updates: the Community tab subscribes to new/changed reports.
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.reports;
  end if;
end;
$$;
