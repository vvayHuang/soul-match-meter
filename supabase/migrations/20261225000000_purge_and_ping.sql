-- Deletes rounds on time, and gives the keepalive something to call.
--
-- sm_tidy (20261221000000_pairings.sql) already deletes rounds older than 48
-- hours, but only when someone opens, joins or asks after a round. With nobody
-- playing, they stayed. The privacy policy promises 48 hours, so the database
-- now does it on its own.
--
-- Safe to run again: scheduling a job under the same name replaces it.

create extension if not exists pg_cron with schema pg_catalog;

-- MARK: Deleting on time

-- Every hour, at :07. Both people's heat grids go with their round.
select cron.schedule(
  'purge-pairings',
  '7 * * * *',
  $$ delete from public.pairings where created_at < now() - interval '48 hours' $$
);

-- pg_cron keeps a line for every run and never clears them. A week is plenty.
select cron.schedule(
  'purge-cron-history',
  '23 3 * * *',
  $$ delete from cron.job_run_details where end_time < now() - interval '7 days' $$
);

-- MARK: Keepalive

-- The database's clock, and nothing else. Free projects are paused after a
-- week with too little activity; .github/workflows/keepalive.yml calls this a
-- few times a day so that doesn't happen.
create or replace function public.sm_ping()
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select now();
$$;

revoke execute on function public.sm_ping() from public, authenticated;
grant execute on function public.sm_ping() to anon;
