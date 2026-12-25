// Run with: node --test tests/web/backend.test.mjs
//
// The pairing server's client against a fake fetch: signing in anonymously,
// keeping and refreshing the session, and what each kind of failure becomes.
// The database side is tested in tests/supabase.

import assert from 'node:assert/strict';
import { copyFileSync, mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';

const URL_BASE = 'https://project.supabase.co';

// A fresh copy of backend.js with a config of its own, so each test starts
// signed out.
let copies = 0;
async function load(url = `${URL_BASE}/`) {
  const dir = mkdtempSync(join(tmpdir(), 'backend-'));
  copyFileSync(new URL('../../web/js/backend.js', import.meta.url), join(dir, 'backend.js'));
  writeFileSync(join(dir, 'config.js'), `export const SUPABASE_URL = '${url}';\nexport const SUPABASE_ANON_KEY = 'anon';\n`);
  copies += 1;
  return import(`${pathToFileURL(join(dir, 'backend.js'))}?${copies}`);
}

function storage() {
  const items = new Map();
  return {
    items,
    getItem: (key) => (items.has(key) ? items.get(key) : null),
    setItem: (key, value) => items.set(key, String(value)),
    removeItem: (key) => items.delete(key),
  };
}

const json = (status, body) => new Response(JSON.stringify(body), { status });
const session = (n, expiresIn = 3600) => ({
  access_token: `access-${n}`,
  refresh_token: `refresh-${n}`,
  expires_at: Math.floor(Date.now() / 1000) + expiresIn,
});

// Records each request and answers from `routes`, a list of [path, handler].
function server(routes) {
  const seen = [];
  globalThis.fetch = async (url, options) => {
    const path = url.replace(URL_BASE, '');
    seen.push({ path, auth: options.headers.Authorization ?? null, body: JSON.parse(options.body) });
    const route = routes.find(([prefix]) => path.startsWith(prefix));
    if (!route) throw new TypeError('offline');
    return route[1](options);
  };
  return seen;
}

test('without a server to call, answers as it does offline', async () => {
  globalThis.localStorage = storage();
  const Backend = await load('');
  const seen = server([]);
  assert.equal(Backend.enabled, false);
  assert.equal(await Backend.join('SM-033000'), null);
  assert.equal(seen.length, 0);
});

test('signs in anonymously once, then reuses the session', async () => {
  globalThis.localStorage = storage();
  const Backend = await load();
  assert.equal(Backend.enabled, true);
  const seen = server([
    ['/auth/v1/signup', () => json(200, session(1))],
    ['/rest/v1/rpc/join_pairing', () => json(200, { ok: true, id: 'r1', host_code: 'SM-033000' })],
  ]);
  assert.deepEqual(await Backend.join('SM-033000'), { ok: true, id: 'r1', host_code: 'SM-033000' });
  await Backend.join('SM-033000');
  assert.deepEqual(seen.map((each) => each.path), ['/auth/v1/signup', '/rest/v1/rpc/join_pairing', '/rest/v1/rpc/join_pairing']);
  assert.equal(seen[1].auth, 'Bearer access-1');
  assert.deepEqual(seen[1].body, { p_code: 'SM-033000' });
  assert.match(globalThis.localStorage.getItem('meter.session.web.v1'), /refresh-1/);
});

test('refreshes a session about to run out', async () => {
  globalThis.localStorage = storage();
  globalThis.localStorage.setItem('meter.session.web.v1', JSON.stringify(session(1, 10)));
  const Backend = await load();
  const seen = server([
    ['/auth/v1/token', () => json(200, session(2))],
    ['/rest/v1/rpc/', () => json(200, { ok: true, status: 'waiting' })],
  ]);
  await Backend.status('r1');
  assert.equal(seen[0].path, '/auth/v1/token?grant_type=refresh_token');
  assert.deepEqual(seen[0].body, { refresh_token: 'refresh-1' });
  assert.equal(seen[1].auth, 'Bearer access-2');
});

test('a refresh token that is no good starts over as someone new', async () => {
  globalThis.localStorage = storage();
  globalThis.localStorage.setItem('meter.session.web.v1', JSON.stringify(session(1, 10)));
  const Backend = await load();
  const seen = server([
    ['/auth/v1/token', () => json(400, { error: 'invalid_grant' })],
    ['/auth/v1/signup', () => json(200, session(3))],
    ['/rest/v1/rpc/', () => json(200, { ok: true })],
  ]);
  await Backend.cancel('r1');
  assert.deepEqual(seen.map((each) => each.path.split('?')[0]), ['/auth/v1/token', '/auth/v1/signup', '/rest/v1/rpc/cancel_pairing']);
});

test('a token turned away is refreshed and the call made again', async () => {
  globalThis.localStorage = storage();
  globalThis.localStorage.setItem('meter.session.web.v1', JSON.stringify(session(1)));
  const Backend = await load();
  let first = true;
  const seen = server([
    ['/auth/v1/token', () => json(200, session(2))],
    ['/rest/v1/rpc/', () => {
      if (first) {
        first = false;
        return json(401, { message: 'JWT expired' });
      }
      return json(200, { ok: true, id: 'r9' });
    }],
  ]);
  assert.deepEqual(await Backend.create('SM-033000'), { ok: true, id: 'r9' });
  assert.deepEqual(seen.map((each) => each.auth), ['Bearer access-1', null, 'Bearer access-2']);
});

test('offline, rate-limited or down is worth another try; anything else is an answer', async () => {
  globalThis.localStorage = storage();
  globalThis.localStorage.setItem('meter.session.web.v1', JSON.stringify(session(1)));
  const Backend = await load();
  server([]);
  assert.equal(await Backend.finish('r1', 'SM-800910'), null);
  server([['/rest/v1/rpc/', () => json(503, {})]]);
  assert.equal(await Backend.finish('r1', 'SM-800910'), null);
  server([['/rest/v1/rpc/', () => json(429, {})]]);
  assert.equal(await Backend.finish('r1', 'SM-800910'), null);
  server([['/rest/v1/rpc/', () => json(404, { message: 'no such function' })]]);
  assert.deepEqual(await Backend.finish('r1', 'SM-800910'), { ok: false, error: 'http_404' });
  server([['/rest/v1/rpc/', () => json(200, { ok: false, error: 'ended' })]]);
  assert.deepEqual(await Backend.finish('r1', 'SM-800910'), { ok: false, error: 'ended' });
});

test('a failed sign-in is not tried again straight away', async () => {
  globalThis.localStorage = storage();
  const Backend = await load();
  const realNow = Date.now;
  let now = realNow();
  Date.now = () => now;
  try {
    const seen = server([
      ['/auth/v1/signup', () => json(429, { message: 'Request rate limit reached' })],
    ]);
    assert.equal(await Backend.create('SM-033000'), null);
    assert.equal(seen.length, 1);
    // In the background: nothing is sent while it waits, which grows.
    now += 10_000;
    assert.equal(await Backend.create('SM-033000'), null);
    assert.equal(seen.length, 1);
    now += 6_000;
    assert.equal(await Backend.status('r1'), null);
    assert.equal(seen.length, 2);
    now += 20_000;
    assert.equal(await Backend.status('r1'), null);
    assert.equal(seen.length, 2, 'the second wait is 30 s');
    // Someone pressing a button waits only 15 s.
    now += 1_000;
    assert.equal(await Backend.join('SM-033000'), null);
    assert.equal(seen.length, 3);
    // Once it works, the waiting is over.
    server([
      ['/auth/v1/signup', () => json(200, session(1))],
      ['/rest/v1/rpc/', () => json(200, { ok: true, status: 'waiting' })],
    ]);
    now += 16_000;
    assert.deepEqual(await Backend.join('SM-033000'), { ok: true, status: 'waiting' });
    assert.deepEqual(await Backend.status('r1'), { ok: true, status: 'waiting' });
  } finally {
    Date.now = realNow;
  }
});

test('the server saying how long to wait is heeded in the background', async () => {
  globalThis.localStorage = storage();
  const Backend = await load();
  const realNow = Date.now;
  let now = realNow();
  Date.now = () => now;
  try {
    const seen = server([
      ['/auth/v1/signup', () => new Response('{}', { status: 429, headers: { 'Retry-After': '600' } })],
    ]);
    await Backend.create('SM-033000');
    now += 5 * 60_000;
    await Backend.create('SM-033000');
    assert.equal(seen.length, 1);
    now += 5 * 60_000 + 1;
    await Backend.create('SM-033000');
    assert.equal(seen.length, 2);
  } finally {
    Date.now = realNow;
  }
});
