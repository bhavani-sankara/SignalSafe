-- Networks from any country, not just India's four.
--
-- The first migrations only allowed 'jio', 'airtel', 'vi' and 'bsnl'. The app
-- now works anywhere, so a network can also be stored as its mobile network
-- code: MCC-MNC, like '404-45' (Airtel Karnataka) or '234-15' (Vodafone UK).
-- Every SIM reports this code, so it's the same worldwide and needs no list.
-- The four old names stay valid, so nothing already saved breaks.

alter domain public.operator drop constraint operator_check;
alter domain public.operator add constraint operator_check
  check (
    value in ('jio', 'airtel', 'vi', 'bsnl')
    or value ~ '^[0-9]{3}-[0-9]{2,3}$'
  );

comment on domain public.operator is
  'A mobile network: its MCC-MNC code (e.g. 404-45), or one of the legacy names jio/airtel/vi/bsnl.';
