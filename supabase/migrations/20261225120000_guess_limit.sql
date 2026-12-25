-- Keeps anyone from going through serials until one works.
--
-- There are only 99,840 serials. Whoever hits one that is waiting can take the
-- round before the person it was meant for and, with both pair photos on, gets
-- the host's heat grid. Two functions say whether a serial is in use:
-- join_pairing, and create_pairing by answering `code_taken`. Both now stop
-- answering an account that guesses wrong too often: `too_many`.
--
--     10 wrong serials an hour, over both functions
--     20 rounds opened an hour
--
-- Someone willing to sign in as many accounts still gets more tries; Supabase
-- limits how many anonymous sign-ins one address may make an hour.
--
-- Safe to run again.

-- MARK: Counting

-- One row per account that has entered or opened a serial lately: how many
-- turned out wrong, and since when that has been counted.
create table if not exists public.serial_misses (
  user_id uuid primary key references auth.users (id) on delete cascade,
  misses integer not null default 0,
  since timestamptz not null default now()
);
create index if not exists serial_misses_since on public.serial_misses (since);

-- Only the functions below touch it.
alter table public.serial_misses enable row level security;
revoke all on public.serial_misses from anon, authenticated;

-- Whether an account has used up its wrong serials for the hour. Holds its row
-- until the call is over, so calls made at once are counted one by one.
create or replace function public.sm_guessed_out(p_user uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  missed integer;
begin
  insert into public.serial_misses as m (user_id) values (p_user)
  on conflict (user_id) do update
    set misses = case when m.since < now() - interval '1 hour' then 0 else m.misses end,
        since = case when m.since < now() - interval '1 hour' then now() else m.since end
  returning m.misses into missed;
  return missed >= 10;
end;
$$;

create or replace function public.sm_count_miss(p_user uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.serial_misses set misses = misses + 1 where user_id = p_user;
$$;

revoke execute on function public.sm_guessed_out(uuid) from public, anon, authenticated;
revoke execute on function public.sm_count_miss(uuid) from public, anon, authenticated;

-- MARK: A (host)

-- As in 20261221000000_pairings.sql, plus `too_many`: too many wrong serials,
-- or too many rounds opened, in the last hour.
create or replace function public.create_pairing(p_code text, p_heat text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  existing public.pairings;
  new_id uuid;
begin
  if me is null then
    return jsonb_build_object('ok', false, 'error', 'signed_out');
  end if;
  if public.sm_serial_set(p_code) is null then
    return jsonb_build_object('ok', false, 'error', 'bad_code');
  end if;
  if not public.sm_heat_ok(p_heat) then
    return jsonb_build_object('ok', false, 'error', 'bad_heat');
  end if;

  perform public.sm_tidy(p_code);

  -- Sending the same serial again (a retry) is fine, whatever the count.
  select * into existing from public.pairings
   where host_code = p_code and host_id = me and status in ('waiting', 'answering');
  if found then
    return jsonb_build_object('ok', true, 'id', existing.id);
  end if;

  if public.sm_guessed_out(me)
     or (select count(*) from public.pairings
          where host_id = me and created_at > now() - interval '1 hour') >= 20 then
    return jsonb_build_object('ok', false, 'error', 'too_many');
  end if;

  if exists (select 1 from public.pairings
              where host_code = p_code and status in ('waiting', 'answering')) then
    perform public.sm_count_miss(me);
    return jsonb_build_object('ok', false, 'error', 'code_taken');
  end if;

  update public.pairings
     set status = 'cancelled', updated_at = now()
   where host_id = me and status in ('waiting', 'answering');

  insert into public.pairings (host_id, host_code, host_heat)
  values (me, p_code, p_heat)
  returning id into new_id;
  return jsonb_build_object('ok', true, 'id', new_id);
exception
  when unique_violation then
    return jsonb_build_object('ok', false, 'error', 'code_taken');
end;
$$;

-- MARK: B (guest)

-- As in 20261221000000_pairings.sql, plus:
--
--     too_many   too many wrong serials in the last hour → 輸入太多次
--
-- A serial that fails its check digit says nothing about anyone's round and
-- isn't counted; nor is B's own round, or one B already took.
create or replace function public.join_pairing(p_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  r public.pairings;
  refusal text;
begin
  if me is null then
    return jsonb_build_object('ok', false, 'error', 'signed_out');
  end if;
  if public.sm_serial_set(p_code) is null then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  if public.sm_guessed_out(me) then
    return jsonb_build_object('ok', false, 'error', 'too_many');
  end if;

  perform public.sm_tidy(p_code);

  -- The open round for this serial if there is one, else its latest.
  select * into r from public.pairings
   where host_code = p_code
   order by (status in ('waiting', 'answering')) desc, created_at desc
   limit 1
   for update;
  if not found then
    refusal := 'not_found';
  elsif r.host_id = me then
    refusal := 'own_code';
  elsif r.status in ('cancelled', 'expired') then
    refusal := 'gone';
  elsif r.status = 'done' or (r.status = 'answering' and r.guest_id is distinct from me) then
    refusal := 'used';
  end if;
  if refusal is not null then
    if refusal <> 'own_code' and r.guest_id is distinct from me then
      perform public.sm_count_miss(me);
    end if;
    return jsonb_build_object('ok', false, 'error', refusal);
  end if;

  update public.pairings
     set guest_id = me,
         status = 'answering',
         joined_at = case when status = 'answering' then joined_at else now() end,
         updated_at = now()
   where id = r.id;
  return jsonb_build_object('ok', true, 'id', r.id, 'host_code', r.host_code);
end;
$$;

-- MARK: Deleting on time

-- Every hour, at :09, the counts that no longer matter. Skipped where pg_cron
-- isn't installed: the tests run on a plain PostgreSQL.
do $$
begin
  if exists (select from pg_catalog.pg_extension where extname = 'pg_cron') then
    perform cron.schedule(
      'purge-serial-misses',
      '9 * * * *',
      $job$ delete from public.serial_misses where since < now() - interval '1 hour' $job$
    );
  end if;
end;
$$;
