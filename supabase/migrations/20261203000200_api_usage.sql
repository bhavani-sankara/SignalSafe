-- ---------------------------------------------------------------------------
-- Rate limits and daily budgets for the Edge Functions, shared by every
-- server instance.
--
-- The functions used to count calls in their own memory only. Supabase runs
-- several copies of a function, each with its own count, so the real limit
-- was "20 a minute per copy", and nothing capped the day's total. The free
-- plans behind them have hard daily limits (openrouteservice 2,000 routes,
-- 500 matrices, 1,000 geocodes; Geoapify 3,000), so one busy caller could
-- use up the day for everyone.
--
-- take_api_calls() counts a call against several buckets at once (say "this
-- address this minute", "this address today", "all routes today") in one
-- round trip, and says which limit, if any, it broke. Only the server
-- (service role) can call it; the app can't see or reset the counts.
-- ---------------------------------------------------------------------------

create table public.api_usage (
  bucket text not null,
  window_start timestamptz not null,
  calls integer not null default 0,
  primary key (bucket, window_start)
);

alter table public.api_usage enable row level security;
revoke all on public.api_usage from anon, authenticated;

-- checks: [{"bucket": "route:ip:1.2.3.4:m", "seconds": 60, "limit": 20}, ...]
-- Returns the position (0-based) of the first check over its limit, or null
-- when every check is within its limit. Every bucket is counted either way.
create or replace function public.take_api_calls(checks jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  c jsonb;
  i integer := 0;
  secs integer;
  win timestamptz;
  n integer;
  over integer;
begin
  for c in select value from jsonb_array_elements(checks) loop
    secs := greatest((c->>'seconds')::integer, 1);
    win := to_timestamp(floor(extract(epoch from now()) / secs) * secs);
    insert into public.api_usage as u (bucket, window_start, calls)
    values (left(c->>'bucket', 200), win, 1)
    on conflict (bucket, window_start) do update set calls = u.calls + 1
    returning calls into n;
    if over is null and n > (c->>'limit')::integer then
      over := i;
    end if;
    i := i + 1;
  end loop;
  -- Now and then, forget windows that are long over.
  if random() < 0.01 then
    delete from public.api_usage where window_start < now() - interval '2 days';
  end if;
  return over;
end;
$$;

revoke execute on function public.take_api_calls(jsonb) from public, anon, authenticated;
grant execute on function public.take_api_calls(jsonb) to service_role;
