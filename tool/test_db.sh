#!/usr/bin/env bash
# Runs the Supabase migrations + seed on a throwaway local Postgres (with
# PostGIS) and then supabase/tests/database_test.sql.
#
# Needs Postgres 15+ with PostGIS, pg_cron and pg_net installed.
# With the Supabase CLI and Docker you can instead run `supabase db reset`.
set -euo pipefail
cd "$(dirname "$0")/.."

PG_BIN="${PG_BIN:-$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -1)}"
PORT="${PORT:-55432}"
DATA="$(mktemp -d /tmp/signalsafe-pg.XXXXXX)"
RUN_AS=()
if [ "$(id -u)" = "0" ]; then
  chown postgres "$DATA"
  RUN_AS=(sudo -u postgres)
  command -v sudo >/dev/null || RUN_AS=(su postgres -s /bin/bash -c)
fi

run() {
  if [ "${RUN_AS[0]:-}" = "su" ]; then "${RUN_AS[@]}" "$*"; else "${RUN_AS[@]}" "$@"; fi
}

cleanup() { run "$PG_BIN/pg_ctl" -D "$DATA" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$DATA"; }
trap cleanup EXIT

run "$PG_BIN/initdb" -D "$DATA" -A trust -U postgres >/dev/null
# Exercise real schedule creation without dispatching any background jobs.
cat >> "$DATA/postgresql.conf" <<'CONF'
shared_preload_libraries = 'pg_cron,pg_net'
cron.database_name = 'postgres'
cron.launch_active_jobs = off
CONF
run "$PG_BIN/pg_ctl" -D "$DATA" -o "-p $PORT -k /tmp -c wal_level=logical" -l "$DATA/log" start >/dev/null

PSQL=(psql -h /tmp -p "$PORT" -U postgres -d postgres -v ON_ERROR_STOP=1 -q)
"${PSQL[@]}" -f supabase/tests/supabase_shim.sql
for f in supabase/migrations/*.sql; do
  echo "migrate  $f"
  "${PSQL[@]}" -f "$f"
done
echo "seed     supabase/seed.sql"
"${PSQL[@]}" -f supabase/seed.sql
echo "test     supabase/tests/database_test.sql"
"${PSQL[@]}" -f supabase/tests/database_test.sql
