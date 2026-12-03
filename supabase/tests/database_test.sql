-- Signal Safe · database tests
--
-- Run with tool/test_db.sh. Every check either passes silently or stops the
-- run with a message. "Alice" and "Bob" are two signed-in users; "anon" is
-- someone using the app without an account.

\set ON_ERROR_STOP on
\set QUIET on
\o /dev/null

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

-- Runs a statement that must fail with a given SQLSTATE.
create function pg_temp.expect_error(stmt text, expected text)
returns void language plpgsql as $$
begin
  execute stmt;
  raise exception 'expected error % but it succeeded: %', expected, stmt
    using errcode = 'XT001';
exception when others then
  if sqlstate = 'XT001' then raise; end if;
  if sqlstate <> expected then
    raise exception 'expected % but got % (%) for: %', expected, sqlstate, sqlerrm, stmt;
  end if;
end;
$$;

create function pg_temp.check(ok boolean, what text)
returns void language plpgsql as $$
begin
  if ok is not true then
    raise exception 'FAILED: %', what;
  end if;
end;
$$;

create function pg_temp.as_user(uid uuid)
returns void language sql as $$
  select set_config('request.jwt.claim.sub', coalesce(uid::text, ''), false);
$$;

grant execute on all functions in schema pg_temp to anon, authenticated;

-- Two users sign up (the trigger should give them profiles).
insert into auth.users (id, email, raw_user_meta_data) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 'alice@example.com', '{"full_name": "Alice Rao"}'),
  ('bbbbbbbb-0000-4000-8000-000000000002', 'bob@example.com', '{}');

select pg_temp.check(
  (select name from public.profiles where id = 'aaaaaaaa-0000-4000-8000-000000000001') = 'Alice Rao',
  'sign-up creates a profile named from metadata');
select pg_temp.check(
  (select count(*) from public.profiles) = 2, 'every sign-up gets a profile');

-- ---------------------------------------------------------------------------
-- Profiles: owner only
-- ---------------------------------------------------------------------------

set role authenticated;
select pg_temp.as_user('aaaaaaaa-0000-4000-8000-000000000001');

select pg_temp.check((select count(*) from public.profiles) = 1, 'Alice sees only her profile');
update public.profiles set preferred_operator = 'airtel', name = 'Alice R';
select pg_temp.check(
  (select preferred_operator from public.profiles) = 'airtel', 'Alice can change her SIM');
select pg_temp.expect_error(
  $$update public.profiles set preferred_operator = 'airtel ' $$, '23514');
-- Any country's network, by its MCC-MNC code.
update public.profiles set preferred_operator = '234-15';
select pg_temp.check(
  (select preferred_operator from public.profiles) = '234-15', 'a UK network code is fine');
select pg_temp.expect_error(
  $$update public.profiles set preferred_operator = '23415' $$, '23514');
update public.profiles set preferred_operator = 'airtel';
select pg_temp.expect_error(
  $$insert into public.profiles (id) values ('cccccccc-0000-4000-8000-000000000003')$$, '42501');

-- Bob can't touch Alice's profile: the update just matches nothing.
select pg_temp.as_user('bbbbbbbb-0000-4000-8000-000000000002');
update public.profiles set name = 'hacked' where id = 'aaaaaaaa-0000-4000-8000-000000000001';
reset role;
select pg_temp.check(
  (select name from public.profiles where id = 'aaaaaaaa-0000-4000-8000-000000000001') = 'Alice R',
  'Bob cannot rename Alice');

-- ---------------------------------------------------------------------------
-- Saved places, trips, recent searches, contacts
-- ---------------------------------------------------------------------------

set role authenticated;
select pg_temp.as_user('aaaaaaaa-0000-4000-8000-000000000001');

insert into public.saved_places (list_type, name, location) values
  ('home', 'Gachibowli', 'SRID=4326;POINT(78.3489 17.4401)'),
  ('favourite', 'Srisailam temple', 'SRID=4326;POINT(78.8687 16.0733)');
select pg_temp.check(
  (select round(lat::numeric, 4) = 17.4401 and round(lng::numeric, 4) = 78.3489
   from public.saved_places where list_type = 'home'),
  'lat/lng columns are filled from the location');
select pg_temp.expect_error(
  $$insert into public.saved_places (list_type, name, location)
    values ('home', 'Second home', 'SRID=4326;POINT(78 17)')$$, '23505');
-- Can't plant a row in someone else's account.
select pg_temp.expect_error(
  $$insert into public.saved_places (user_id, name, location)
    values ('bbbbbbbb-0000-4000-8000-000000000002', 'x', 'SRID=4326;POINT(78 17)')$$, '42501');

insert into public.trips (name, origin_name, origin, destination_name, destination, route_id, offline_prepared)
values ('Hyderabad to Srisailam – Weekend Trip', 'Gachibowli', 'SRID=4326;POINT(78.3489 17.4401)',
        'Srisailam', 'SRID=4326;POINT(78.8687 16.0733)', 'nh765', true);
select pg_temp.check((select count(*) from public.trips) = 1, 'Alice saved a trip');

select public.record_search('Srisailam');
select public.record_search('srisailam  ');
select public.record_search('Hospitals near NH765');
select pg_temp.check((select count(*) from public.recent_searches) = 2, 'same search is stored once');
select pg_temp.check(
  (select query from public.recent_searches order by searched_at desc limit 1) = 'Hospitals near NH765',
  'newest search first');
select public.record_search('search ' || g) from generate_series(1, 25) g;
select pg_temp.check((select count(*) from public.recent_searches) = 20, 'recent searches capped at 20');

insert into public.emergency_contacts (name, phone, preferred) values ('Meera Reddy', '+91 98490 11223', true);
select pg_temp.expect_error(
  $$insert into public.emergency_contacts (name, phone, preferred) values ('Ravi', '+91 90000 00000', true)$$,
  '23505');
select pg_temp.expect_error(
  $$insert into public.emergency_contacts (name, phone) values ('Bad', 'call me maybe')$$, '23514');

-- Bob sees none of it.
select pg_temp.as_user('bbbbbbbb-0000-4000-8000-000000000002');
select pg_temp.check((select count(*) from public.saved_places) = 0, 'Bob sees no saved places of Alice');
select pg_temp.check((select count(*) from public.trips) = 0, 'Bob sees no trips of Alice');
select pg_temp.check((select count(*) from public.recent_searches) = 0, 'Bob sees no searches of Alice');
select pg_temp.check((select count(*) from public.emergency_contacts) = 0, 'Bob sees no contacts of Alice');
delete from public.trips;
reset role;
select pg_temp.check((select count(*) from public.trips) = 1, 'Bob cannot delete Alice''s trip');

-- Signed out: nothing personal at all.
set role anon;
select pg_temp.as_user(null);
select pg_temp.expect_error($$select * from public.trips$$, '42501');
select pg_temp.expect_error($$select * from public.profiles$$, '42501');
reset role;

-- ---------------------------------------------------------------------------
-- Community reports
-- ---------------------------------------------------------------------------

-- Seed data is visible to everyone, even signed out.
set role anon;
select pg_temp.check(
  (select count(*) from public.reports_in_view(78.0, 15.5, 79.5, 18.0)) = 8,
  'anon sees the 8 seeded reports in the Hyderabad–Srisailam box');
select pg_temp.check(
  (select count(*) from public.reports_in_view(70.0, 10.0, 71.0, 11.0)) = 0,
  'nothing outside the box');
select pg_temp.expect_error(
  $$insert into public.reports (location, level, operator, tech)
    values ('SRID=4326;POINT(78.35 17.44)', 'good', 'jio', '5G')$$, '42501');
reset role;

set role authenticated;
select pg_temp.as_user('aaaaaaaa-0000-4000-8000-000000000001');
insert into public.reports (location, level, operator, tech, comment)
values ('SRID=4326;POINT(78.35 17.44)', 'weak', 'vi', '4G', 'Drops inside the mall');
-- Faking counts or authorship is refused.
select pg_temp.expect_error(
  $$insert into public.reports (location, level, operator, tech, agree_count)
    values ('SRID=4326;POINT(78.35 17.44)', 'good', 'jio', '5G', 999)$$, '42501');
select pg_temp.expect_error(
  $$insert into public.reports (user_id, location, level, operator, tech)
    values ('bbbbbbbb-0000-4000-8000-000000000002', 'SRID=4326;POINT(78.35 17.44)', 'good', 'jio', '5G')$$,
  '42501');
select pg_temp.expect_error(
  $$update public.reports set agree_count = 999$$, '42501');
-- Can't vote on your own report.
select pg_temp.expect_error(
  $$insert into public.report_votes (report_id, vote)
    select id, 'agree' from public.reports where comment = 'Drops inside the mall'$$, 'P0001');
select pg_temp.check(
  (select mine from public.reports_in_view(78.3, 17.4, 78.4, 17.5) where comment = 'Drops inside the mall'),
  'reports_in_view marks Alice''s own report');

-- Bob agrees, then changes his mind.
select pg_temp.as_user('bbbbbbbb-0000-4000-8000-000000000002');
insert into public.report_votes (report_id, vote)
  select id, 'agree' from public.reports where comment = 'Drops inside the mall';
select pg_temp.check(
  (select agree_count from public.reports where comment = 'Drops inside the mall') = 1, 'agree counted');
select pg_temp.check(
  (select my_vote from public.reports_in_view(78.3, 17.4, 78.4, 17.5) where comment = 'Drops inside the mall') = 'agree',
  'reports_in_view returns Bob''s vote');
update public.report_votes set vote = 'disagree';
select pg_temp.check(
  (select agree_count = 0 and disagree_count = 1 from public.reports where comment = 'Drops inside the mall'),
  'changed vote is recounted');
select pg_temp.expect_error(
  $$insert into public.report_votes (report_id, vote)
    select id, 'agree' from public.reports where comment = 'Drops inside the mall'$$, '23505');
reset role;

-- Three people say it's outdated → hidden from others, still visible to its author.
insert into auth.users (id) select ('dddddddd-0000-4000-8000-00000000000' || g)::uuid from generate_series(1, 3) g;
insert into public.report_votes (report_id, user_id, vote)
  select r.id, ('dddddddd-0000-4000-8000-00000000000' || g)::uuid, 'outdated'
  from public.reports r, generate_series(1, 3) g where r.comment = 'Drops inside the mall';
select pg_temp.check(
  (select hidden from public.reports where comment = 'Drops inside the mall'), 'outdated report hidden');
set role anon;
select pg_temp.check(
  (select count(*) from public.reports where comment = 'Drops inside the mall') = 0, 'hidden from the public');
reset role;
set role authenticated;
select pg_temp.as_user('aaaaaaaa-0000-4000-8000-000000000001');
select pg_temp.check(
  (select count(*) from public.reports where comment = 'Drops inside the mall') = 1, 'author still sees it');

-- Rate limit: 10 an hour.
insert into public.reports (location, level, operator, tech)
  select 'SRID=4326;POINT(78.35 17.44)', 'good', 'jio', '5G' from generate_series(1, 9);
select pg_temp.expect_error(
  $$insert into public.reports (location, level, operator, tech)
    values ('SRID=4326;POINT(78.35 17.44)', 'good', 'jio', '5G')$$, 'P0001');
reset role;

-- ---------------------------------------------------------------------------
-- Signal coverage v1 (one candidate approach)
-- ---------------------------------------------------------------------------

select pg_temp.check(public.network_family('405-857') = 'jio', 'Jio code maps to jio');
select pg_temp.check(public.network_family('404-45') = 'airtel', 'Airtel code maps to airtel');
select pg_temp.check(public.network_family('234-15') = '234-15', 'unknown codes are their own family');
select pg_temp.check(public.network_family('404-78') = 'vi', '404-78 is Vi (Madhya Pradesh), not BSNL');
select pg_temp.check(public.network_family('405-908') = 'vi', 'newer Vi codes map to vi');
select pg_temp.check(public.network_family('404-91') = '404-91', 'Aircel (shut 2018) is not Airtel');
select pg_temp.check(public.score_level(public.dbm_score(-80, '4G')) = 'good', '-80 dBm 4G is good');
select pg_temp.check(public.score_level(public.dbm_score(-118, '4G')) = 'none', '-118 dBm 4G is none');

-- A Jio tower in the middle of nowhere (imports run as the service role).
insert into public.towers (radio, operator, area, cell, location, range_m)
values ('LTE', '405-857', 1, 1,
  extensions.st_setsrid(extensions.st_makepoint(78.30, 15.20), 4326)::extensions.geography, 3000);

set role anon;
select pg_temp.expect_error($$insert into public.towers (radio, operator, area, cell, location)
  values ('LTE', '405-857', 1, 2, extensions.st_makepoint(78, 15)::extensions.geography)$$, '42501');
select pg_temp.expect_error($$select public.rebuild_coverage(78.2, 15.1, 78.4, 15.3)$$, '42501');
select pg_temp.expect_error($$insert into public.signal_samples (location, operator, tech, dbm)
  values (extensions.st_makepoint(78.3, 15.2)::extensions.geography, '405-857', '4G', -90)$$, '42501');
select pg_temp.check((select count(*) from public.towers) = 1, 'towers are public');
reset role;

select pg_temp.check(public.rebuild_coverage(78.25, 15.15, 78.35, 15.25) > 0, 'rebuild writes squares');

set role anon;
select pg_temp.check(
  (select level from public.coverage_along('[[15.20, 78.30], [15.40, 78.30]]'::jsonb)
   where idx = 0 and family = 'jio') = 'good',
  'right by the tower: good Jio');
select pg_temp.check(
  not exists (select 1 from public.coverage_along('[[15.20, 78.30], [15.40, 78.30]]'::jsonb) where idx = 1),
  'no data is unknown, not "none"');
reset role;

-- Alice's phone keeps reading almost nothing by that tower (a hill?).
set role authenticated;
select pg_temp.as_user('aaaaaaaa-0000-4000-8000-000000000001');
insert into public.signal_samples (location, operator, tech, dbm)
select extensions.st_setsrid(extensions.st_makepoint(78.30, 15.20), 4326)::extensions.geography,
  '405-857', '4G', -120
from generate_series(1, 12);
select pg_temp.check((select count(*) from public.signal_samples) = 0, 'readings can''t be read back');
select pg_temp.expect_error($$insert into public.signal_samples (location, operator, tech, dbm, user_id)
  values (extensions.st_makepoint(78.3, 15.2)::extensions.geography, '405-857', '4G', -90,
  'bbbbbbbb-0000-4000-8000-000000000002')$$, '42501');
reset role;

select public.rebuild_coverage(78.25, 15.15, 78.35, 15.25);
select pg_temp.check(
  (select level from public.coverage_along('[[15.20, 78.30]]'::jsonb) where family = 'jio') in ('none', 'weak'),
  'real readings outweigh the tower guess');
select pg_temp.check(
  (select confidence from public.coverage_cells
   where cell = extensions.st_geohash(extensions.st_setsrid(extensions.st_makepoint(78.30, 15.20), 4326), 6)
     and family = 'jio') > 0.8,
  'many readings mean high confidence');
select pg_temp.expect_error($$select public.rebuild_coverage(70, 10, 80, 20)$$, 'P0001');

-- ---------------------------------------------------------------------------
-- Help points
-- ---------------------------------------------------------------------------

set role anon;
select pg_temp.check(
  (select kind from public.nearest_pois(17.4401, 78.3489, array['hospital']) limit 1) = 'hospital',
  'nearest_pois filters by kind');
select pg_temp.check(
  (select bool_and(distance_m <= 25000) from public.nearest_pois(17.4401, 78.3489)),
  'nearest_pois stays inside 25 km');
select pg_temp.check(
  (select array_agg(distance_m order by distance_m) = array_agg(distance_m)
   from public.nearest_pois(17.4401, 78.3489)),
  'nearest_pois sorted closest first');
select pg_temp.check(
  (select count(*) from public.pois_along_route(
     '[[78.3489, 17.4401], [78.60, 16.50], [78.8687, 16.0733]]'::jsonb, array['recovery'], 10)) >= 1,
  'recovery points found along the Srisailam road');
select pg_temp.check(
  (select array_agg(along_fraction order by along_fraction) = array_agg(along_fraction)
   from public.pois_along_route('[[78.3489, 17.4401], [78.60, 16.50], [78.8687, 16.0733]]'::jsonb)),
  'pois_along_route in driving order');
select pg_temp.expect_error(
  $$insert into public.pois (id, kind, name, location) values ('x', 'fuel', 'Fake', 'SRID=4326;POINT(78 17)')$$,
  '42501');
reset role;

-- ---------------------------------------------------------------------------
-- "Near X" landmarks
-- ---------------------------------------------------------------------------

insert into public.pois (id, kind, name, location, source, notable) values
  ('t_temple', 'place_of_worship', 'Sri Bhramaramba temple', 'SRID=4326;POINT(78.8687 16.0733)', 'manual', 3),
  ('t_shop', 'shop', 'Tea stall', 'SRID=4326;POINT(78.8690 16.0760)', 'manual', 0),
  ('t_village', 'village', 'Dornala', 'SRID=4326;POINT(79.0950 15.9000)', 'manual', 2);

set role anon;
select pg_temp.check(public.compass(0) = 'N' and public.compass(44) = 'NE'
  and public.compass(359) = 'N' and public.compass(-90) = 'W', 'compass words');
select pg_temp.check(public.say_distance(412) = '400 m' and public.say_distance(1234) = '1.2 km'
  and public.say_distance(12345) = '12 km', 'distances said like people say them');
-- ~350 m north of the temple, with a tea stall even closer: the temple wins.
select pg_temp.check(
  (select description from public.describe_location(16.0765, 78.8687))
    = '350 m N of Sri Bhramaramba temple',
  'a well-known place beats a closer shop');
select pg_temp.check(
  (select description from public.describe_location(16.0733, 78.8687)) = 'At Sri Bhramaramba temple',
  'standing right at it');
-- Open highway 5 km from the village: falls back to the village.
select pg_temp.check(
  (select landmark from public.describe_location(15.9400, 79.0950)) = 'Dornala',
  'falls back to the nearest village');
select pg_temp.check(
  not exists (select 1 from public.describe_location(10.0, 10.0)), 'nothing nearby → no row');
-- Offline pack for the Srisailam road: help, landmarks near the road, the
-- far village left out (it's 30 km off), all in driving order.
select pg_temp.check(
  (select jsonb_array_length(public.offline_pack(
     '[[78.3489, 17.4401], [78.60, 16.50], [78.8687, 16.0733]]'::jsonb) -> 'help')) >= 3,
  'offline pack has help points along the road');
select pg_temp.check(
  (select public.offline_pack('[[78.3489, 17.4401], [78.60, 16.50], [78.8687, 16.0733]]'::jsonb)
     -> 'landmarks' -> 0 ->> 0) = 'Sri Bhramaramba temple',
  'offline pack lists the best-known landmark first');
select pg_temp.check(
  not (public.offline_pack('[[78.3489, 17.4401], [78.60, 16.50], [78.8687, 16.0733]]'::jsonb)
       -> 'landmarks')::text like '%Dornala%',
  'far-off places stay out of the pack');
select pg_temp.check(
  (select bool_and(true) from jsonb_array_elements(public.offline_pack(
     '[[78.3489, 17.4401], [78.8687, 16.0733]]'::jsonb) -> 'reports')) is not false,
  'reports come as a list');
reset role;
delete from public.pois where id in ('t_temple', 't_shop', 't_village');

-- ---------------------------------------------------------------------------
-- Live shares
-- ---------------------------------------------------------------------------

set role authenticated;
select pg_temp.as_user('aaaaaaaa-0000-4000-8000-000000000001');
insert into public.live_shares (destination_name, last_location, last_seen_at)
values ('Srisailam', 'SRID=4326;POINT(78.60 16.50)', now());
select pg_temp.expect_error(
  $$insert into public.live_shares (expires_at) values (now() + interval '3 days')$$, '23514');
reset role;

set role anon;
select pg_temp.as_user(null);
select pg_temp.expect_error($$select token from public.live_shares$$, '42501');
reset role;
select set_config('test.token', (select token from public.live_shares limit 1), false);
set role anon;
select pg_temp.check(
  (select first_name = 'Alice' and destination_name = 'Srisailam'
   from public.get_live_share(current_setting('test.token'))),
  'anyone with the link sees first name + destination');
select pg_temp.check(
  (select count(*) from public.get_live_share('not-a-token')) = 0, 'wrong token sees nothing');
reset role;
update public.live_shares set created_at = now() - interval '9 hours', expires_at = now() - interval '1 hour';
set role anon;
select pg_temp.check(
  (select count(*) from public.get_live_share(current_setting('test.token'))) = 0, 'expired link sees nothing');
reset role;

-- ---------------------------------------------------------------------------
-- Push: devices and who to alert
-- ---------------------------------------------------------------------------

set role authenticated;
select pg_temp.as_user('aaaaaaaa-0000-4000-8000-000000000001');
select public.register_device('alice-phone-token-0123456789', 'android');
select public.register_device('alice-phone-token-0123456789', 'android'); -- twice is fine
select pg_temp.check((select count(*) from public.device_tokens) = 1, 'Alice sees her phone');
select pg_temp.expect_error(
  $$insert into public.device_tokens (token, platform) values ('sneaky-token-0123456789', 'ios')$$, '42501');

-- Bob reports no signal halfway along Alice's saved Srisailam trip.
select pg_temp.as_user('bbbbbbbb-0000-4000-8000-000000000002');
select pg_temp.check((select count(*) from public.device_tokens) = 0, 'Bob can''t see Alice''s phone');
insert into public.reports (location, level, operator, tech, comment)
values ('SRID=4326;POINT(78.6114 16.75)', 'none', 'jio', '4G', 'push test near');
insert into public.reports (location, level, operator, tech, comment)
values ('SRID=4326;POINT(77.0 13.0)', 'none', 'jio', '4G', 'push test far');
insert into public.reports (location, level, operator, tech, comment)
values ('SRID=4326;POINT(78.6114 16.75)', 'good', 'jio', '4G', 'push test good');
select pg_temp.expect_error(
  $$select * from public.who_to_alert_for_report(gen_random_uuid())$$, '42501');
reset role;

select pg_temp.check(
  (select token from public.who_to_alert_for_report(
     (select id from public.reports where comment = 'push test near')))
    = 'alice-phone-token-0123456789',
  'Alice hears about a dead zone on her saved route');
select pg_temp.check(
  not exists (select 1 from public.who_to_alert_for_report(
     (select id from public.reports where comment = 'push test far'))),
  'nobody hears about a report far from their trips');
select pg_temp.check(
  not exists (select 1 from public.who_to_alert_for_report(
     (select id from public.reports where comment = 'push test good'))),
  'good signal is not news');
update public.profiles set notify_prefs = notify_prefs || '{"blackspots": false}'
  where id = 'aaaaaaaa-0000-4000-8000-000000000001';
select pg_temp.check(
  not exists (select 1 from public.who_to_alert_for_report(
     (select id from public.reports where comment = 'push test near'))),
  'blackspot alerts switched off → no push');
update public.profiles set notify_prefs = notify_prefs || '{"blackspots": true}'
  where id = 'aaaaaaaa-0000-4000-8000-000000000001';

-- The phone changes hands: Bob signs in on it, so it's his now.
set role authenticated;
select pg_temp.as_user('bbbbbbbb-0000-4000-8000-000000000002');
select public.register_device('alice-phone-token-0123456789', 'android');
select pg_temp.as_user('aaaaaaaa-0000-4000-8000-000000000001');
select pg_temp.check((select count(*) from public.device_tokens) = 0, 'Alice no longer owns it');
select pg_temp.as_user('bbbbbbbb-0000-4000-8000-000000000002');
select public.unregister_device('alice-phone-token-0123456789');
select pg_temp.check((select count(*) from public.device_tokens) = 0, 'Bob signed out → gone');
reset role;
delete from public.reports where comment like 'push test%';

-- ---------------------------------------------------------------------------
-- Delete my account
-- ---------------------------------------------------------------------------

set role authenticated;
select pg_temp.as_user('aaaaaaaa-0000-4000-8000-000000000001');
select public.delete_my_account();
reset role;
select pg_temp.check(
  not exists (select 1 from auth.users where id = 'aaaaaaaa-0000-4000-8000-000000000001'), 'login removed');
select pg_temp.check(
  not exists (select 1 from public.trips) and not exists (select 1 from public.saved_places)
  and not exists (select 1 from public.emergency_contacts), 'personal rows removed');
select pg_temp.check(
  (select count(*) from public.reports where user_id is null and comment = 'Drops inside the mall') = 1,
  'reports stay, without an author');
set role anon;
select pg_temp.expect_error($$select public.delete_my_account()$$, '42501');
reset role;

-- ---------------------------------------------------------------------------
-- Report pushes: each report alerts once (push-report-alert claims it).
-- ---------------------------------------------------------------------------
reset role;
with r as (select id from public.reports order by created_at desc limit 1),
     first as (update public.reports set alerted_at = now()
               where id = (select id from r) and alerted_at is null returning 1)
select pg_temp.check((select count(*) from first) = 1, 'first claim wins');
with r as (select id from public.reports order by created_at desc limit 1),
     second as (update public.reports set alerted_at = now()
                where id = (select id from r) and alerted_at is null returning 1)
select pg_temp.check((select count(*) from second) = 0, 'a replay claims nothing');
-- People can't reset a report's alert to send it again.
set role authenticated;
select pg_temp.expect_error($$update public.reports set alerted_at = null$$, '42501');
reset role;

-- ---------------------------------------------------------------------------
-- Shared rate limits for the Edge Functions (take_api_calls).
-- ---------------------------------------------------------------------------
reset role;
set role service_role;
select pg_temp.check(public.take_api_calls(
  '[{"bucket":"t:a","seconds":60,"limit":2},{"bucket":"t:b","seconds":86400,"limit":5}]') is null,
  'first call is within limits');
select pg_temp.check(public.take_api_calls(
  '[{"bucket":"t:a","seconds":60,"limit":2},{"bucket":"t:b","seconds":86400,"limit":5}]') is null,
  'second call is within limits');
select pg_temp.check(public.take_api_calls(
  '[{"bucket":"t:a","seconds":60,"limit":2},{"bucket":"t:b","seconds":86400,"limit":5}]') = 0,
  'third call breaks the minute limit (position 0)');
select pg_temp.check(public.take_api_calls(
  '[{"bucket":"t:c","seconds":60,"limit":9},{"bucket":"t:b","seconds":86400,"limit":3}]') = 1,
  'reports the limit that broke (position 1)');
reset role;
select pg_temp.check(
  (select calls from public.api_usage where bucket = 't:b') = 4,
  'every bucket is counted, even when another one is over');
set role anon;
select pg_temp.expect_error($$select public.take_api_calls('[]')$$, '42501');
select pg_temp.expect_error($$select * from public.api_usage$$, '42501');
reset role;
set role authenticated;
select pg_temp.expect_error($$select public.take_api_calls('[]')$$, '42501');
reset role;

\o
\echo 'All database tests passed.'
