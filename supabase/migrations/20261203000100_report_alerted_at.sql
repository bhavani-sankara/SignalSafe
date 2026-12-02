-- ---------------------------------------------------------------------------
-- Each report sends its "signal trouble on your route" push at most once.
--
-- push-report-alert claims a report by setting alerted_at where it's still
-- empty (an atomic update), so a replayed or duplicated webhook call can't
-- send the same alert twice. Only the server (service role) writes it;
-- the app never reads it.
-- ---------------------------------------------------------------------------

alter table public.reports add column alerted_at timestamptz;

comment on column public.reports.alerted_at is
  'When push-report-alert sent this report''s push. Null = not sent yet.';
