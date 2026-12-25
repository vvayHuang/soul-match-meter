// The pairing server: Supabase, called over plain HTTP with no library.
//
// Each browser signs in anonymously once and keeps its session, so the server
// knows which rounds are its own. Nobody signs up and nothing personal is
// sent. The rules live in the database (supabase/migrations): who may join a
// round, a serial used once, 24 hours to answer.
//
// Every call resolves to the function's answer, `{ ok: true, … }` or
// `{ ok: false, error }`, or to null when it is worth another try (offline,
// rate-limited or the server is down). Nothing here throws.

import { SUPABASE_ANON_KEY, SUPABASE_URL } from './config.js';

// Without both values there is nothing to call: every call answers null, as
// it does offline.
export const enabled = Boolean(SUPABASE_URL && SUPABASE_ANON_KEY);

const BASE = SUPABASE_URL.replace(/\/+$/, '');
const TIMEOUT_MS = 8000;
const SESSION_KEY = 'meter.session.web.v1';
// Refresh a little before the access token runs out.
const EARLY_S = 60;

let session = loadSession();
// One sign-in at a time; everyone else waits on the same one.
let signingIn = null;

// After a sign-in fails, the next waits: 15 s, doubling up to 10 minutes, or
// longer when the server says so. Supabase lets one address make only so
// many anonymous sign-ins an hour, and a page that kept asking every few
// seconds in the background would use them all up. Someone pressing a button
// waits only the first 15 s.
const FIRST_WAIT_MS = 15_000;
const LONGEST_WAIT_MS = 10 * 60_000;
let signInWait = { failures: 0, at: 0, until: 0 };

// A sign-in failed: wait longer before the next. `response` may say how long.
function signInFailed(response = null) {
  const failures = signInWait.failures + 1;
  let wait = Math.min(LONGEST_WAIT_MS, FIRST_WAIT_MS * 2 ** (failures - 1));
  const retryAfter = Number(response?.headers?.get('Retry-After'));
  if (retryAfter > 0) wait = Math.max(wait, Math.min(retryAfter * 1000, 60 * 60_000));
  const now = Date.now();
  signInWait = { failures, at: now, until: now + wait };
  return new Error('sign-in failed');
}

function loadSession() {
  try {
    const saved = JSON.parse(localStorage.getItem(SESSION_KEY));
    const whole = saved
      && typeof saved.access_token === 'string'
      && typeof saved.refresh_token === 'string'
      && typeof saved.expires_at === 'number';
    return whole ? saved : null;
  } catch {
    return null;
  }
}

function saveSession(next) {
  session = next;
  try {
    if (next) localStorage.setItem(SESSION_KEY, JSON.stringify(next));
    else localStorage.removeItem(SESSION_KEY);
  } catch {
    // Nowhere to keep it: this tab signs in again next time it opens.
  }
}

function call(path, { token = null, body = {}, keepalive = false } = {}) {
  const headers = { apikey: SUPABASE_ANON_KEY, 'Content-Type': 'application/json' };
  if (token) headers.Authorization = `Bearer ${token}`;
  return fetch(BASE + path, {
    method: 'POST',
    headers,
    body: JSON.stringify(body),
    cache: 'no-store',
    keepalive,
    signal: keepalive ? undefined : AbortSignal.timeout?.(TIMEOUT_MS),
  });
}

const retry = (status) => status === 429 || status >= 500;

// The session in an auth answer, or null.
async function sessionFrom(response) {
  const data = await response.json();
  if (typeof data?.access_token !== 'string' || typeof data?.refresh_token !== 'string') return null;
  const expiresAt = typeof data.expires_at === 'number'
    ? data.expires_at
    : Math.floor(Date.now() / 1000) + (Number(data.expires_in) || 3600);
  return { access_token: data.access_token, refresh_token: data.refresh_token, expires_at: expiresAt };
}

// A fresh access token: the one kept, refreshed when it is about to run out,
// or a new anonymous sign-in when there is none or the old one was revoked.
// Throws when the server can't be reached; the caller tries again later.
async function signIn(pressed) {
  if (session && session.expires_at - EARLY_S > Date.now() / 1000) return session.access_token;
  // Still waiting after a failed one: don't ask yet.
  const until = pressed ? signInWait.at + FIRST_WAIT_MS : signInWait.until;
  if (signInWait.failures > 0 && Date.now() < until) throw new Error('waiting to sign in again');
  try {
    const token = await signInNow();
    signInWait = { failures: 0, at: 0, until: 0 };
    return token;
  } catch (error) {
    throw error.response ? signInFailed(error.response) : signInFailed();
  }
}

// Throws with the failed answer attached, when there was one.
function refused(response) {
  const error = new Error(`auth ${response.status}`);
  error.response = response;
  return error;
}

async function signInNow() {
  if (session) {
    const response = await call('/auth/v1/token?grant_type=refresh_token', {
      body: { refresh_token: session.refresh_token },
    });
    if (response.ok) {
      const next = await sessionFrom(response);
      if (next) {
        saveSession(next);
        return next.access_token;
      }
    }
    if (retry(response.status)) throw refused(response);
    // The refresh token is no good any more: start over as someone new.
    saveSession(null);
  }
  const response = await call('/auth/v1/signup', { body: { data: {} } });
  const next = response.ok ? await sessionFrom(response) : null;
  if (!next) throw refused(response);
  saveSession(next);
  return next.access_token;
}

// Someone pressed 重試: a sign-in that failed waits only as long as it would
// for a pressed button, not the whole backoff.
export function hurry() {
  signInWait.until = Math.min(signInWait.until, signInWait.at + FIRST_WAIT_MS);
}

function token(pressed = false) {
  signingIn ??= signIn(pressed).finally(() => {
    signingIn = null;
  });
  return signingIn;
}

// Calls one of the database's functions, once more with a fresh token if the
// first is turned away.
async function rpc(name, args, { keepalive = false, pressed = false } = {}) {
  if (!enabled) return null;
  try {
    for (let attempt = 0; attempt < 2; attempt++) {
      const response = await call(`/rest/v1/rpc/${name}`, { token: await token(pressed), body: args, keepalive });
      if (response.status === 401 && attempt === 0) {
        if (session) saveSession({ ...session, expires_at: 0 });
        continue;
      }
      if (retry(response.status)) return null;
      if (!response.ok) return { ok: false, error: `http_${response.status}` };
      const answer = await response.json();
      return answer && typeof answer.ok === 'boolean' ? answer : { ok: false, error: 'bad_answer' };
    }
    return null;
  } catch {
    return null;
  }
}

// MARK: A (host)

// A finished measuring: open a round for their serial, with their heat grid
// when the pair photo is on. `{ ok, id }`; `code_taken` asks for another
// serial, `too_many` to wait.
export function create(code, heat = null) {
  return rpc('create_pairing', { p_code: code, p_heat: heat });
}

// How A's round is going: `{ ok, status }`, plus `guest_code`, `guest_heat`
// and `finished_at` once it is done.
export function status(id) {
  return rpc('pairing_status', { p_id: id });
}

// A ends the round. `{ ok: false, error: 'done' }` when B got there first.
export function cancel(id, pressed = false) {
  return rpc('cancel_pairing', { p_id: id }, { pressed });
}

// MARK: B (guest)

// B entered a serial: `{ ok, id, host_code }`, or not_found, own_code, used,
// gone or too_many.
export function join(code) {
  return rpc('join_pairing', { p_code: code }, { pressed: true });
}

// B walked away before finishing. Fire and forget; kept alive past the page.
export function leave(id) {
  rpc('leave_pairing', { p_id: id }, { keepalive: true });
}

// B finished measuring: `{ ok, host_heat }`, or ended or used.
export function finish(id, code, heat = null) {
  return rpc('finish_pairing', { p_id: id, p_code: code, p_heat: heat });
}
