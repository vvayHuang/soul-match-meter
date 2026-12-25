-- The pairing functions, on a plain PostgreSQL with Supabase stubbed in.
-- Run with (needs a throwaway database):
--
--     psql -v ON_ERROR_STOP=1 -d <scratch db> \
--       -f tests/supabase/supabase-stub.sql \
--       -f supabase/migrations/20261221000000_pairings.sql \
--       -f supabase/migrations/20261225120000_guess_limit.sql \
--       -f tests/supabase/pairings.test.sql
--
-- Serials: SM-033000, SM-800910 and SM-954457 share a question draw;
-- SM-921604 has another one.

\set QUIET on

insert into auth.users values
  ('00000000-0000-0000-0000-00000000000a'),
  ('00000000-0000-0000-0000-00000000000b'),
  ('00000000-0000-0000-0000-00000000000c'),
  ('00000000-0000-0000-0000-00000000000d'),
  ('00000000-0000-0000-0000-00000000000e');

-- Calls `call` as `who`, the way a signed-in browser would.
create function pg_temp.as_user(who text, call text) returns jsonb language plpgsql as $$
declare
  answer jsonb;
begin
  perform set_config('request.jwt.claim.sub', who, true);
  execute 'set local role authenticated';
  execute 'select ' || call into answer;
  execute 'reset role';
  return answer;
end;
$$;

create function pg_temp.expect(label text, got jsonb, want jsonb) returns void language plpgsql as $$
begin
  if not (got @> want) then
    raise exception '% : got %, want %', label, got, want;
  end if;
  raise notice 'ok  %', label;
end;
$$;

do $$
declare
  a constant text := '00000000-0000-0000-0000-00000000000a';
  b constant text := '00000000-0000-0000-0000-00000000000b';
  c constant text := '00000000-0000-0000-0000-00000000000c';
  heat constant text := repeat('A', 16384);
  made jsonb;
  first_id text;
  second text;
begin
  -- Serial checks.
  perform pg_temp.expect('bad check digit', pg_temp.as_user(a, $q$public.create_pairing('SM-033001')$q$), '{"ok":false,"error":"bad_code"}');
  perform pg_temp.expect('bad grid', pg_temp.as_user(a, $q$public.create_pairing('SM-033000', 'xyz')$q$), '{"ok":false,"error":"bad_heat"}');

  -- ① A opens a round.
  made := pg_temp.as_user(a, format('public.create_pairing(%L, %L)', 'SM-033000', heat));
  perform pg_temp.expect('create', made, '{"ok":true}');
  first_id := made->>'id';
  perform pg_temp.expect('create again is a retry', pg_temp.as_user(a, $q$public.create_pairing('SM-033000')$q$), jsonb_build_object('ok', true, 'id', first_id));
  perform pg_temp.expect('same serial, someone else', pg_temp.as_user(c, $q$public.create_pairing('SM-033000')$q$), '{"ok":false,"error":"code_taken"}');
  perform pg_temp.expect('status waiting', pg_temp.as_user(a, format('public.pairing_status(%L)', first_id)), '{"ok":true,"status":"waiting"}');
  perform pg_temp.expect('status is A''s only', pg_temp.as_user(b, format('public.pairing_status(%L)', first_id)), '{"ok":false,"error":"not_found"}');

  -- B's serial checks.
  perform pg_temp.expect('join: no such round', pg_temp.as_user(b, $q$public.join_pairing('SM-954457')$q$), '{"ok":false,"error":"not_found"}');
  perform pg_temp.expect('join: typo', pg_temp.as_user(b, $q$public.join_pairing('SM-033001')$q$), '{"ok":false,"error":"not_found"}');
  perform pg_temp.expect('join: own serial', pg_temp.as_user(a, $q$public.join_pairing('SM-033000')$q$), '{"ok":false,"error":"own_code"}');

  -- ② B takes it; nobody else can.
  perform pg_temp.expect('join', pg_temp.as_user(b, $q$public.join_pairing('SM-033000')$q$), jsonb_build_object('ok', true, 'id', first_id, 'host_code', 'SM-033000'));
  perform pg_temp.expect('join again (B came back)', pg_temp.as_user(b, $q$public.join_pairing('SM-033000')$q$), '{"ok":true}');
  perform pg_temp.expect('join: busy', pg_temp.as_user(c, $q$public.join_pairing('SM-033000')$q$), '{"ok":false,"error":"used"}');
  perform pg_temp.expect('status answering', pg_temp.as_user(a, format('public.pairing_status(%L)', first_id)), '{"status":"answering"}');

  -- B walks away: ② → ①, and C can take it.
  perform pg_temp.as_user(b, format('public.leave_pairing(%L)', first_id));
  perform pg_temp.expect('status back to waiting', pg_temp.as_user(a, format('public.pairing_status(%L)', first_id)), '{"status":"waiting"}');
  perform pg_temp.expect('C joins', pg_temp.as_user(c, $q$public.join_pairing('SM-033000')$q$), '{"ok":true}');
  perform pg_temp.expect('B can no longer finish', pg_temp.as_user(b, format('public.finish_pairing(%L, %L)', first_id, 'SM-800910')), '{"ok":false,"error":"used"}');

  -- A lock left alone for 15 minutes lets go.
  update public.pairings set joined_at = now() - interval '16 minutes' where public.pairings.id = first_id::uuid;
  perform pg_temp.expect('B takes it after the lock lapsed', pg_temp.as_user(b, $q$public.join_pairing('SM-033000')$q$), '{"ok":true}');

  -- ③ B finishes.
  perform pg_temp.expect('finish: wrong draw', pg_temp.as_user(b, format('public.finish_pairing(%L, %L)', first_id, 'SM-921604')), '{"ok":false,"error":"bad_code"}');
  perform pg_temp.expect('finish: A''s own serial', pg_temp.as_user(b, format('public.finish_pairing(%L, %L)', first_id, 'SM-033000')), '{"ok":false,"error":"bad_code"}');
  perform pg_temp.expect('finish, both photos on', pg_temp.as_user(b, format('public.finish_pairing(%L, %L, %L)', first_id, 'SM-800910', heat)), jsonb_build_object('ok', true, 'host_heat', heat));
  perform pg_temp.expect('finish again is a retry', pg_temp.as_user(b, format('public.finish_pairing(%L, %L, %L)', first_id, 'SM-800910', heat)), '{"ok":true}');
  perform pg_temp.expect('A reads the result', pg_temp.as_user(a, format('public.pairing_status(%L)', first_id)), jsonb_build_object('status', 'done', 'guest_code', 'SM-800910', 'guest_heat', heat));
  perform pg_temp.expect('join: used', pg_temp.as_user(c, $q$public.join_pairing('SM-033000')$q$), '{"ok":false,"error":"used"}');
  perform pg_temp.expect('cancel after done', pg_temp.as_user(a, format('public.cancel_pairing(%L)', first_id)), '{"ok":false,"error":"done"}');

  -- A new round with the same serial later is a new round.
  made := pg_temp.as_user(c, $q$public.create_pairing('SM-033000')$q$);
  perform pg_temp.expect('serial free again once done', made, '{"ok":true}');

  -- ✕ A ends a round while B is measuring.
  made := pg_temp.as_user(a, $q$public.create_pairing('SM-954457')$q$);
  second := made->>'id';
  perform pg_temp.expect('join second', pg_temp.as_user(b, $q$public.join_pairing('SM-954457')$q$), '{"ok":true}');
  perform pg_temp.expect('A ends it', pg_temp.as_user(a, format('public.cancel_pairing(%L)', second)), '{"ok":true}');
  perform pg_temp.expect('B finishes: ended', pg_temp.as_user(b, format('public.finish_pairing(%L, %L)', second, 'SM-800910')), '{"ok":false,"error":"ended"}');
  perform pg_temp.expect('join: gone', pg_temp.as_user(c, $q$public.join_pairing('SM-954457')$q$), '{"ok":false,"error":"gone"}');

  -- A new round ends A's open one.
  made := pg_temp.as_user(a, $q$public.create_pairing('SM-921604')$q$);
  second := made->>'id';
  perform pg_temp.as_user(a, $q$public.create_pairing('SM-800910')$q$);
  perform pg_temp.expect('older round ended', pg_temp.as_user(a, format('public.pairing_status(%L)', second)), '{"status":"cancelled"}');

  -- ✕ 24 hours without B.
  update public.pairings set created_at = now() - interval '25 hours' where host_code = 'SM-800910';
  perform pg_temp.expect('join: expired', pg_temp.as_user(b, $q$public.join_pairing('SM-800910')$q$), '{"ok":false,"error":"gone"}');

  -- Only one side's photo on: nobody gets a grid.
  made := pg_temp.as_user(a, $q$public.create_pairing('SM-954457')$q$);
  second := made->>'id';
  perform pg_temp.as_user(b, $q$public.join_pairing('SM-954457')$q$);
  made := pg_temp.as_user(b, format('public.finish_pairing(%L, %L, %L)', second, 'SM-800910', heat));
  if made ? 'host_heat' and made->'host_heat' <> 'null'::jsonb then
    raise exception 'guest got a grid from a host without the photo: %', made;
  end if;
  made := pg_temp.as_user(a, format('public.pairing_status(%L)', second));
  if made->'guest_heat' <> 'null'::jsonb then
    raise exception 'host without the photo got a grid: %', made;
  end if;
  raise notice 'ok  one photo is no photo';

  -- Rows go after 48 hours.
  update public.pairings set created_at = now() - interval '49 hours' where public.pairings.id = first_id::uuid;
  perform pg_temp.as_user(c, $q$public.join_pairing('SM-921604')$q$);
  if exists (select 1 from public.pairings where public.pairings.id = first_id::uuid) then
    raise exception 'old row still there';
  end if;
  raise notice 'ok  rows older than 48 h are deleted';
end;
$$;

-- Going through serials stops working after ten wrong ones.
do $$
declare
  a constant text := '00000000-0000-0000-0000-00000000000a';
  d constant text := '00000000-0000-0000-0000-00000000000d';
  e constant text := '00000000-0000-0000-0000-00000000000e';
  made jsonb;
  open_id text;
begin
  delete from public.pairings;
  delete from public.serial_misses;
  made := pg_temp.as_user(a, $q$public.create_pairing('SM-033000')$q$);
  open_id := made->>'id';

  -- What isn't a guess isn't counted.
  for i in 1..12 loop
    perform pg_temp.as_user(d, $q$public.join_pairing('SM-033001')$q$);
    perform pg_temp.as_user(a, $q$public.join_pairing('SM-033000')$q$);
  end loop;
  perform pg_temp.expect('typos are not counted', pg_temp.as_user(d, $q$public.join_pairing('SM-921604')$q$), '{"error":"not_found"}');
  perform pg_temp.expect('own serial is not counted', pg_temp.as_user(a, $q$public.join_pairing('SM-033000')$q$), '{"error":"own_code"}');

  -- Nine more make ten; then not even the right one works.
  for i in 1..9 loop
    perform pg_temp.expect('wrong serial ' || i + 1, pg_temp.as_user(d, $q$public.join_pairing('SM-921604')$q$), '{"error":"not_found"}');
  end loop;
  perform pg_temp.expect('an eleventh is refused', pg_temp.as_user(d, $q$public.join_pairing('SM-921604')$q$), '{"ok":false,"error":"too_many"}');
  perform pg_temp.expect('so is the right one', pg_temp.as_user(d, $q$public.join_pairing('SM-033000')$q$), '{"ok":false,"error":"too_many"}');
  perform pg_temp.expect('and opening a round', pg_temp.as_user(d, $q$public.create_pairing('SM-921604')$q$), '{"ok":false,"error":"too_many"}');
  perform pg_temp.expect('A''s round is still waiting', pg_temp.as_user(a, format('public.pairing_status(%L)', open_id)), '{"status":"waiting"}');
  perform pg_temp.expect('nobody else is held up', pg_temp.as_user(e, $q$public.join_pairing('SM-033000')$q$), '{"ok":true}');
  perform pg_temp.as_user(e, format('public.leave_pairing(%L)', open_id));

  -- An hour later it works again.
  update public.serial_misses set since = now() - interval '61 minutes' where user_id = d::uuid;
  perform pg_temp.expect('an hour later', pg_temp.as_user(d, $q$public.join_pairing('SM-033000')$q$), '{"ok":true}');

  -- Opening rounds to see which serials are taken is counted too.
  for i in 1..10 loop
    perform pg_temp.expect('taken serial ' || i, pg_temp.as_user(e, $q$public.create_pairing('SM-033000')$q$), '{"error":"code_taken"}');
  end loop;
  perform pg_temp.expect('an eleventh taken serial', pg_temp.as_user(e, $q$public.create_pairing('SM-033000')$q$), '{"ok":false,"error":"too_many"}');

  -- Twenty rounds an hour. A already has one; sending it again is no new one.
  for i in 1..19 loop
    perform pg_temp.expect('round ' || i + 1, pg_temp.as_user(a, format('public.create_pairing(%L)', case when i % 2 = 0 then 'SM-954457' else 'SM-921604' end)), '{"ok":true}');
  end loop;
  perform pg_temp.expect('a retry of the last', pg_temp.as_user(a, $q$public.create_pairing('SM-921604')$q$), '{"ok":true}');
  perform pg_temp.expect('a twenty-first round', pg_temp.as_user(a, $q$public.create_pairing('SM-954457')$q$), '{"ok":false,"error":"too_many"}');

  -- C needs a round of its own for the checks below.
  perform pg_temp.as_user('00000000-0000-0000-0000-00000000000c', $q$public.create_pairing('SM-800910')$q$);
end;
$$;

-- What a browser can see of the table on its own.
set role authenticated;
set request.jwt.claim.sub = '00000000-0000-0000-0000-00000000000c';
do $$
declare
  seen integer;
begin
  select count(*) into seen from public.pairings;
  if seen <> (select count(*) from public.pairings where auth.uid() in (host_id, guest_id)) or seen = 0 then
    raise exception 'C sees % rows', seen;
  end if;
  begin
    perform host_heat from public.pairings;
    raise exception 'heat grids are readable';
  exception when insufficient_privilege then
    null;
  end;
  begin
    insert into public.pairings (host_id, host_code) values (auth.uid(), 'SM-921604');
    raise exception 'rows can be written directly';
  exception when insufficient_privilege then
    null;
  end;
  begin
    perform public.sm_tidy('SM-921604');
    raise exception 'sm_tidy is callable';
  exception when insufficient_privilege then
    null;
  end;
  begin
    perform misses from public.serial_misses;
    raise exception 'serial_misses is readable';
  exception when insufficient_privilege then
    null;
  end;
  begin
    perform public.sm_guessed_out(auth.uid());
    raise exception 'sm_guessed_out is callable';
  exception when insufficient_privilege then
    null;
  end;
  raise notice 'ok  a browser reads only its own rows, never the grids, and writes nothing';
end;
$$;
reset role;
set role anon;
do $$
begin
  perform public.join_pairing('SM-921604');
  raise exception 'anon can call the functions';
exception when insufficient_privilege then
  raise notice 'ok  signed-out callers get nothing';
end;
$$;
reset role;
