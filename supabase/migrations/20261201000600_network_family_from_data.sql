-- network_family(code) from the data file, not hand-written patterns.
--
-- The patterns in 20261201000500_signal_coverage.sql had 404-78 as BSNL (it's
-- Vi, Madhya Pradesh), missed seven live Vi codes, and had Aircel's 404-91
-- (shut in 2018) as Airtel. These lists are the Indian networks' codes
-- from assets/regions.json (tool/build_regions.py), so the app and the
-- database agree on every code; tool/test_network_family.py fails if they
-- drift apart. The one addition: Vodafone India codes that no SIM uses any
-- more stay Vi here, because old tower rows in OpenCellID still carry them.

create or replace function public.network_family(op text)
returns text
language sql
immutable
as $$
  select case
    when op in ('jio', 'airtel', 'vi', 'bsnl') then op
    when op in ('405-840', '405-854', '405-855', '405-856', '405-857', '405-858', '405-859', '405-860', '405-861', '405-862', '405-863', '405-864', '405-865', '405-866', '405-867', '405-868', '405-869', '405-870', '405-871', '405-872', '405-873', '405-874') then 'jio'
    when op in ('404-02', '404-03', '404-10', '404-16', '404-31', '404-40', '404-45', '404-49', '404-70', '404-90', '404-92', '404-93', '404-94', '404-95', '404-96', '404-97', '404-98', '405-51', '405-52', '405-53', '405-54', '405-55', '405-56') then 'airtel'
    when op in ('404-01', '404-05', '404-07', '404-11', '404-14', '404-15', '404-20', '404-22', '404-30', '404-43', '404-46', '404-56', '404-60', '404-78', '404-82', '404-86', '405-67', '405-70', '405-750', '405-751', '405-753', '405-755', '405-908',
      -- Former Vodafone India codes, kept for old tower rows.
      '404-13', '404-27', '404-84', '404-88', '405-66', '405-752', '405-754', '405-756') then 'vi'
    when op in ('404-34', '404-38', '404-51', '404-53', '404-54', '404-55', '404-57', '404-58', '404-59', '404-62', '404-64', '404-66', '404-71', '404-72', '404-73', '404-74', '404-75', '404-76', '404-77', '404-79', '404-80', '404-81') then 'bsnl'
    else op
  end;
$$;
