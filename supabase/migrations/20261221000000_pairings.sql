-- Pairing rounds for 靈魂配對測量儀, on Supabase.
--
-- One row per round. A (the host) measures first and gets a serial; B (the
-- guest) types it in or opens A's link, measures, and A sees the result.
--
--     waiting   ① A is done, the serial can be used
--     answering ② B entered the serial and is measuring; nobody else can take it
--     done      ③ B finished; both sides can see the result
--     cancelled ✕ A ended the round
--     expired   ✕ 24 hours went by without B finishing
--
-- B walking away puts ② back to ①: on purpose (leave_pairing), or on its own
-- 15 minutes after B took the serial. A serial is used once.
--
-- Nobody signs up: each browser signs in anonymously and gets its own user id.
-- Clients never write the table directly. Every change goes through the
-- functions below, which check who is asking and what state the round is in.
-- Rows are deleted 48 hours after they were made.
--
-- The serial rules (check digit, question draw) are the same as
-- web/js/serial-codec.js and soul-match-meter/Model/SerialCodec.swift.

-- MARK: Tables

create table public.pairings (
  id uuid primary key default gen_random_uuid(),
  host_id uuid not null references auth.users (id) on delete cascade,
  host_code text not null,
  -- The pair photo: each side's heat grid, when they had it on.
  host_heat text,
  guest_id uuid references auth.users (id) on delete set null,
  guest_code text,
  guest_heat text,
  status text not null default 'waiting'
    check (status in ('waiting', 'answering', 'done', 'cancelled', 'expired')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  joined_at timestamptz,
  finished_at timestamptz
);

-- At most one open round per serial.
create unique index pairings_open_code on public.pairings (host_code)
  where status in ('waiting', 'answering');
create index pairings_code on public.pairings (host_code, created_at desc);
create index pairings_host on public.pairings (host_id, created_at desc);
create index pairings_guest on public.pairings (guest_id);
create index pairings_created on public.pairings (created_at);

-- Where a device can be reached when its round finishes. Not used yet: it is
-- here for iOS push (APNs) and Web Push later.
create table public.push_tokens (
  user_id uuid not null references auth.users (id) on delete cascade,
  platform text not null check (platform in ('apns', 'webpush')),
  token text not null check (length(token) <= 4096),
  updated_at timestamptz not null default now(),
  primary key (user_id, platform)
);

-- MARK: Row level security

alter table public.pairings enable row level security;
alter table public.push_tokens enable row level security;

-- Each side can read its own rounds, and only those. The heat grids are left
-- out: they are handed over by the functions below, and only once a round is
-- done.
revoke all on public.pairings from anon, authenticated;
grant select (id, host_id, host_code, guest_id, guest_code, status, created_at, updated_at, joined_at, finished_at)
  on public.pairings to authenticated;

create policy "pairings: read your own rounds" on public.pairings
  for select to authenticated
  using (auth.uid() = host_id or auth.uid() = guest_id);

revoke all on public.push_tokens from anon, authenticated;
grant select, insert, update, delete on public.push_tokens to authenticated;

create policy "push_tokens: your own" on public.push_tokens
  for all to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

-- MARK: Helpers

-- Which question draw a serial carries (0 … 119), or null when it isn't a
-- serial: wrong length, wrong check digit or out of range.
create or replace function public.sm_serial_set(p_code text)
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  weights constant integer[] := array[1, 3, 7, 9, 1];
  digits text;
  total integer := 0;
  value integer;
begin
  if p_code is null or p_code !~ '^SM-[0-9]{6}$' then
    return null;
  end if;
  digits := substr(p_code, 4);
  for i in 1..5 loop
    total := total + substr(digits, i, 1)::integer * weights[i];
  end loop;
  if substr(digits, 6, 1)::integer <> (10 - total % 10) % 10 then
    return null;
  end if;
  value := substr(digits, 1, 5)::integer;
  -- 13 nonces × 120 draws × 64 answer combinations.
  if value >= 13 * 7680 then
    return null;
  end if;
  return (value % 7680) / 64;
end;
$$;

-- A heat grid as the web version sends it: 96 × 128 (or the older 48 × 64)
-- bytes, base64.
create or replace function public.sm_heat_ok(p_heat text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select p_heat is null
    or (length(p_heat) in (16384, 4096) and p_heat ~ '^[A-Za-z0-9+/]+$');
$$;

-- Brings rounds up to date before they are read: open ones past 24 hours
-- expire, and a guest who took a serial 15 minutes ago and never finished
-- lets go of it. Rows older than 48 hours are deleted.
create or replace function public.sm_tidy(p_code text)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.pairings
     set status = 'expired', updated_at = now()
   where host_code = p_code
     and status in ('waiting', 'answering')
     and created_at < now() - interval '24 hours';

  update public.pairings
     set status = 'waiting', updated_at = now()
   where host_code = p_code
     and status = 'answering'
     and joined_at < now() - interval '15 minutes';

  delete from public.pairings where created_at < now() - interval '48 hours';
$$;

-- MARK: A (host)

-- A finished measuring: open a round for their serial. Any other round A still
-- has open is ended first, so A has one at a time. `code_taken` means someone
-- else has an open round with the same serial: mint another and try again.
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

  select * into existing from public.pairings
   where host_code = p_code and status in ('waiting', 'answering');
  if found then
    -- Sending the same serial again (a retry) is fine.
    if existing.host_id = me then
      return jsonb_build_object('ok', true, 'id', existing.id);
    end if;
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

-- A asks how their round is going. Once it is done, B's serial comes with it,
-- and B's heat grid when both had the pair photo on.
create or replace function public.pairing_status(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  r public.pairings;
begin
  select * into r from public.pairings where id = p_id and host_id = me;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  perform public.sm_tidy(r.host_code);
  select * into r from public.pairings where id = p_id;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;

  if r.status = 'done' then
    return jsonb_build_object(
      'ok', true,
      'status', r.status,
      'guest_code', r.guest_code,
      'guest_heat', case when r.host_heat is not null then r.guest_heat end,
      'finished_at', r.finished_at
    );
  end if;
  return jsonb_build_object('ok', true, 'status', r.status);
end;
$$;

-- A ends the round. `done` means B finished first: the result is there to read.
create or replace function public.cancel_pairing(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  r public.pairings;
begin
  select * into r from public.pairings where id = p_id and host_id = me for update;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  if r.status = 'done' then
    return jsonb_build_object('ok', false, 'error', 'done');
  end if;
  if r.status in ('waiting', 'answering') then
    update public.pairings set status = 'cancelled', updated_at = now() where id = p_id;
  end if;
  return jsonb_build_object('ok', true);
end;
$$;

-- MARK: B (guest)

-- B entered a serial. On success B holds it (②) and gets the round's id and
-- A's serial, which carries the questions to answer.
--
--     not_found  no round has this serial          → 序號錯誤
--     own_code   it's B's own round                → 請輸入對方的序號
--     used       finished, or someone else is on it → 已經被用過了
--     gone       A ended it, or it expired          → 已失效
create or replace function public.join_pairing(p_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  r public.pairings;
begin
  if me is null then
    return jsonb_build_object('ok', false, 'error', 'signed_out');
  end if;
  if public.sm_serial_set(p_code) is null then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;

  perform public.sm_tidy(p_code);

  -- The open round for this serial if there is one, else its latest.
  select * into r from public.pairings
   where host_code = p_code
   order by (status in ('waiting', 'answering')) desc, created_at desc
   limit 1
   for update;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  if r.host_id = me then
    return jsonb_build_object('ok', false, 'error', 'own_code');
  end if;
  if r.status in ('cancelled', 'expired') then
    return jsonb_build_object('ok', false, 'error', 'gone');
  end if;
  if r.status = 'done' then
    return jsonb_build_object('ok', false, 'error', 'used');
  end if;
  if r.status = 'answering' and r.guest_id is distinct from me then
    return jsonb_build_object('ok', false, 'error', 'used');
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

-- B walked away before finishing: the serial is free again (② → ①).
create or replace function public.leave_pairing(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.pairings
     set status = 'waiting', updated_at = now()
   where id = p_id and guest_id = auth.uid() and status = 'answering';
  return jsonb_build_object('ok', true);
end;
$$;

-- B finished measuring: file B's serial, and hand back A's heat grid when both
-- had the pair photo on. Sending it again (a retry) answers the same way.
--
--     ended  A ended the round while B was measuring → 對方已結束這一輪
--     used   someone else took the serial
create or replace function public.finish_pairing(p_id uuid, p_code text, p_heat text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  r public.pairings;
begin
  select * into r from public.pairings where id = p_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  if public.sm_serial_set(p_code) is distinct from public.sm_serial_set(r.host_code)
     or p_code = r.host_code then
    return jsonb_build_object('ok', false, 'error', 'bad_code');
  end if;
  if not public.sm_heat_ok(p_heat) then
    return jsonb_build_object('ok', false, 'error', 'bad_heat');
  end if;

  if r.status = 'done' then
    if r.guest_id = me and r.guest_code = p_code then
      return jsonb_build_object('ok', true, 'host_heat', case when r.guest_heat is not null then r.host_heat end);
    end if;
    return jsonb_build_object('ok', false, 'error', 'used');
  end if;
  if r.status = 'cancelled' then
    return jsonb_build_object('ok', false, 'error', 'ended');
  end if;
  if r.guest_id is distinct from me then
    return jsonb_build_object('ok', false, 'error', 'used');
  end if;
  -- B was on it, so a round that ran past 24 hours meanwhile still finishes.
  if r.status = 'expired' and r.joined_at is null then
    return jsonb_build_object('ok', false, 'error', 'ended');
  end if;

  update public.pairings
     set guest_code = p_code,
         guest_heat = p_heat,
         status = 'done',
         finished_at = now(),
         updated_at = now()
   where id = p_id;
  return jsonb_build_object('ok', true, 'host_heat', case when p_heat is not null then r.host_heat end);
end;
$$;

-- MARK: Who may call what

revoke execute on function public.sm_serial_set(text) from public, anon;
revoke execute on function public.sm_heat_ok(text) from public, anon;
revoke execute on function public.sm_tidy(text) from public, anon, authenticated;
revoke execute on function public.create_pairing(text, text) from public, anon;
revoke execute on function public.pairing_status(uuid) from public, anon;
revoke execute on function public.cancel_pairing(uuid) from public, anon;
revoke execute on function public.join_pairing(text) from public, anon;
revoke execute on function public.leave_pairing(uuid) from public, anon;
revoke execute on function public.finish_pairing(uuid, text, text) from public, anon;

grant execute on function public.create_pairing(text, text) to authenticated;
grant execute on function public.pairing_status(uuid) to authenticated;
grant execute on function public.cancel_pairing(uuid) to authenticated;
grant execute on function public.join_pairing(text) to authenticated;
grant execute on function public.leave_pairing(uuid) to authenticated;
grant execute on function public.finish_pairing(uuid, text, text) to authenticated;
