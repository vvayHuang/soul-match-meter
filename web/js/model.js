// The instrument's whole state. Ported from
// soul-match-meter/Model/MeterModel.swift: same flow, same rules, same timings.
// Each serial carries its owner's answers (see serial-codec.js), and the
// report is computed only from the two serials, so both sides agree. The
// pairing server only carries the guest's serial back to the host — and, with
// the pair photo on, each side's heat grid to the other (see heat.js).
//
// The pairing server is Supabase when it is set up (see backend.js and
// config.js): one round per serial, used once, which the host can end. Until
// then it is the older Cloudflare relay (relay.js).

import * as Backend from './backend.js';
import * as Camera from './camera.js';
import { QUESTION_BANK, SNAPSHOT_META, TEXT } from './content.js';
import * as Heat from './heat.js';
import * as Relay from './relay.js';
import { computeReport } from './report.js';
import * as Codec from './serial-codec.js';
import * as Shutter from './shutter.js';
import {
  FACTORY_SETTINGS, loadHistory, loadIntroSeen, loadSettings, loadUnsentReply, saveHistory, saveIntroSeen,
  saveSettings, saveUnsentReply,
} from './storage.js';

// How long a handed-off serial stays answerable.
const VALID_FOR = 24 * 60 * 60 * 1000;

const DUR_ADVANCE = 260;
const DUR_LOCK = 520;
const DUR_TOAST = 1800;
const BOOT_MS = 2400;
const BOOT_REDUCED_MS = 1600;

export const state = {
  // Navigation
  screen: 'boot',
  mode: 'host', // 'host' | 'guest'

  // Serial entry
  input: '',
  codeError: '',
  // What the error line offers to do instead: 'startHost' or null.
  codeErrorAction: null,
  // The serial is being checked with the pairing server.
  joining: false,
  // The guest's round on the pairing server, once they've joined it.
  pairingId: null,

  // Calibration
  questionIndex: 0,
  answers: [null, null, null],
  // Which three bank questions this exchange uses. The host draws them; the
  // guest reads them out of the host's serial.
  questionSet: [0, 1, 2],

  // Hold
  holding: false,
  holdPct: 0,
  dropped: false,

  // Receipt / peer
  copied: false,
  shared: false,
  sent: false,
  // 05b: the id of the entry whose reply came in while its receipt was showing.
  replyArrived: null,
  // Empty until this browser has finished a measurement.
  myCode: '',
  // The other person's serial, once entered and validated.
  peerCode: null,
  // The palette this measurement was taken in. Its receipt and report keep
  // it, even if the setting changes while it waits for the reply.
  snapshotPalette: FACTORY_SETTINGS.palette,
  // This measurement's heat grid, and the key the other side's grid comes
  // back for. Both null when the pair photo was off when it was taken.
  myHeat: null,
  myKey: null,

  // Report
  barsOn: false,
  scoreAnim: null,
  // The report 06 / 08c shows: this exchange's, once recorded, or a log entry's.
  viewing: null,

  // Settings — none of these change a result.
  palette: FACTORY_SETTINGS.palette,
  holdSeconds: FACTORY_SETTINGS.holdSeconds,
  shutter: FACTORY_SETTINGS.shutter,
  // Swap heat grids with the other person, so reports show the pair.
  pairPhoto: FACTORY_SETTINGS.pairPhoto,

  // Log
  history: [],

  // Chrome
  toast: '',
  confirming: false,
  // Home: a line that stays until the next step, e.g. the host ended the round.
  notice: '',
  // Home: the id of the waiting entry whose round is about to be ended, or
  // whether starting over has to end the one still waiting first.
  confirmingEnd: null,
  confirmingNewRound: false,
  // Home: whether joining someone else's round has to end the one still
  // waiting first.
  confirmingJoin: false,
  // 04: whether dropping the measurement under way waits on an answer.
  confirmingAbandon: false,
  // 08: whether emptying the log waits on an answer.
  confirmingClear: false,
  // The pairing server didn't answer the last try (offline, or it is down).
  // Shown, with a way to try again, while something is waiting on it.
  offline: false,
};

// Whether pairing goes through Supabase rather than the relay.
export const pairingServer = Backend.enabled;

let reducedMotion = false;
// Digits from a `?s=` link, held until the boot sequence (and the first
// run's introduction) hands over.
let linkDigits = null;
// Digits from a link, held while home asks about a round still waiting.
let joinDigits = null;
// Whether the first run's introduction is still to be shown.
let introPending = false;
// Where the receipt's back button leads: the log when the receipt was
// reopened from it, home otherwise.
let receiptOrigin = 'home';

const listeners = new Set();
let bootTimer;
let holdTimer;
let lockTimer;
let scoreTimer;
// Set while a picked answer settles before the next question.
let answerTimer = null;
let toastTimer;

// Relay
// A guest's reply the relay hasn't taken yet; retried until it has, and kept
// across reloads so closing the page doesn't strand the host.
let unsentReply = null;
let lastSend = 0;
let lastAsk = 0;
let asking = false;
// A waiting host's key the relay hasn't taken yet is retried the same way.
let lastFile = 0;
let filing = false;
// A guest's finished round is on its way to the server right now.
let sendingReply = false;
// How many times fetching a reply's grid has failed, by entry id.
const heatTries = new Map();
// Ids of waiting entries whose guest is measuring right now.
const answeringIds = new Set();
// The host's grid, when it came back before the guest's report was recorded.
let arrivedHeat = null;

export function subscribe(listener) {
  listeners.add(listener);
}

function emit() {
  for (const listener of listeners) listener();
}

export function init(options = {}) {
  reducedMotion = Boolean(options.reducedMotion);
  linkDigits = options.linkDigits ?? null;
  state.history = loadHistory();
  // Someone who has measured here before has already found their way.
  if (state.history.length > 0) saveIntroSeen();
  introPending = !loadIntroSeen();
  Object.assign(state, loadSettings());
  Camera.setPalette(state.palette);
  // Past 24 h the host's serial has expired; there is no one left to send to.
  const unsent = loadUnsentReply();
  setUnsentReply(unsent && Date.now() < unsent.since + VALID_FOR ? unsent : null);
  expireStale();
  // Once a second, like the instrument's other readings. Timers are throttled
  // in a background tab; the first tick after coming back catches up.
  let lastLog = logSignature();
  setInterval(() => {
    expireStale();
    tickRelay();
    const log = logSignature();
    if (log !== lastLog) {
      lastLog = log;
      if (state.screen === 'home' || state.screen === 'history') emit();
    }
  }, 1000);
  armBoot();
}

// MARK: Derived values

// The three questions in play, in serial order.
export function questions() {
  return state.questionSet.map((index) => QUESTION_BANK[index]);
}

export function currentQuestion() {
  const all = questions();
  return all[Math.min(state.questionIndex, all.length - 1)];
}

// 0…1 of the way from the 23.6 °C floor to the 41.8 °C white-hot peak.
export function holdFraction() {
  return state.holdPct / 100;
}

export function liveTemperature() {
  return 23.6 + holdFraction() * 18.2;
}

// Shown on the receipt, before any peer exists — so it's from my serial only.
export function imageNumber() {
  return `IMG_0${372914 + (Codec.stableHash(state.myCode) % 80)}`;
}

export function receiptRows() {
  const all = questions();
  return [
    { key: 'HOLD TIME', value: `${state.holdSeconds.toFixed(1)}s` },
    { key: 'PEAK TEMP', value: '41.8 °C' },
    { key: 'EMISSIVITY', value: '0.80' },
    {
      key: 'ANSWERS',
      value: state.answers
        .map((answer, index) => (answer === null ? '—' : Array.from(all[index].options[answer]).slice(0, 2).join('')))
        .join(' / '),
    },
    { key: 'VALID FOR', value: '24H' },
  ];
}

// This exchange's report, as the report screen shows it.
export function liveReport() {
  return {
    ...computeReport(state.myCode, state.peerCode, state.questionSet),
    palette: state.snapshotPalette,
    heat: state.myHeat,
    peerHeat: null,
  };
}

// This side's frozen frame for a grid: the camera's own snapshot while it is
// still the one in memory, else the grid repainted. `fallback` when no grid.
function ownFrame(grid, palette, fallback) {
  if (!grid) return fallback;
  return grid === Camera.snapshotGrid() ? Camera.snapshot() : Heat.url(grid, palette);
}

// The receipt's frozen frame as an image address, or null for the still.
export function receiptFrame() {
  return ownFrame(state.myHeat, state.snapshotPalette, Camera.snapshot());
}

// The two halves of a report's field as image addresses: this side's frozen
// frame over the peer's. Null where the still stands in. A report from the
// log (`archived`) has only what was saved with it.
export function reportFrames(report, archived) {
  return {
    top: ownFrame(report.heat, report.palette, archived ? null : Camera.snapshot()),
    peer: report.peerHeat ? Heat.url(report.peerHeat, report.palette) : null,
  };
}

// The palette the screen in view is drawn in: a receipt and a report keep the
// one they were taken in, everything else follows the setting.
export function fieldPalette() {
  if (state.screen === 'receipt') return state.snapshotPalette;
  if (state.screen === 'report' || state.screen === 'historyReport') return (state.viewing ?? liveReport()).palette;
  return state.palette;
}

// The serial has left this browser: copied now, or on an earlier visit.
export function handedOff() {
  return state.sent || state.copied;
}

// The receipt's round is being answered right now (pairing server only).
export function answering() {
  const entry = state.history.find((each) => each.serial === state.myCode && each.status === 'waiting');
  return Boolean(entry && answeringIds.has(entry.id));
}

// The receipt's round isn't open on the pairing server yet: the serial can't
// be answered until it is (it keeps trying in the background).
export function opening() {
  if (!pairingServer) return false;
  const entry = state.history.find((each) => each.serial === state.myCode && each.status === 'waiting');
  return Boolean(entry && !entry.filed);
}

// Something is waiting on the pairing server: a round to open or to ask
// after, or a guest's finished round to send.
function awaitingServer() {
  if (!pairingServer) return false;
  return Boolean(unsentReply?.pairing) || state.history.some((entry) => entry.status === 'waiting');
}

// 網路不穩，重試中: the server didn't answer, and something is waiting on it.
export function retrying() {
  return state.offline && awaitingServer();
}

// The guest's finished round hasn't reached the server yet, for want of an answer.
export function replyStuck() {
  return state.offline && Boolean(unsentReply?.pairing);
}

// Whether the receipt can open the system share sheet.
export function canShare() {
  return typeof navigator.share === 'function';
}

// Whole hours left to reply, rounded up and never below 1.
export function hoursLeft(entry, now = Date.now()) {
  if (entry.sentAt === null) return 1;
  return Math.max(1, Math.ceil((entry.sentAt + VALID_FOR - now) / 3_600_000));
}

// 01b / 01c: the newest exchange still waiting on its reply or its reading.
export function pending() {
  return state.history.find((entry) => entry.status === 'waiting' || entry.status === 'unread') ?? null;
}

// Home's plate: the exchange still in flight, else a round that ran out its
// 24 h unanswered, until another round takes its place on top.
export function plate() {
  const top = state.history[0];
  return pending() ?? (top?.status === 'expired' ? top : null);
}

// Whether tapping a log entry leads anywhere (see `open`).
export function canOpen(entry) {
  if (entry.status === 'waiting') return true;
  if (entry.status === 'expired') return false;
  return entry.report !== null;
}

// What home's plate and the log's rows are drawn from.
function logSignature() {
  const entry = pending();
  const statuses = state.history.map((each) => `${each.id}:${each.status}`).join(',');
  return `${statuses}|${entry ? hoursLeft(entry) : ''}`;
}

// MARK: Navigation

// `report` is what 06 / 08c will show; without one, 06 records this
// exchange's report and shows that.
export function go(next, report = null) {
  clearTimeout(bootTimer);
  clearInterval(holdTimer);
  clearTimeout(lockTimer);
  clearInterval(scoreTimer);
  clearTimeout(answerTimer);
  answerTimer = null;
  clearTimeout(toastTimer);
  state.screen = next;
  state.viewing = report;
  state.holding = false;
  state.holdPct = 0;
  state.dropped = false;
  state.shared = false;
  state.replyArrived = null;
  state.toast = '';
  state.confirming = false;
  state.confirmingEnd = null;
  state.confirmingNewRound = false;
  state.confirmingJoin = false;
  joinDigits = null;
  state.confirmingAbandon = false;
  state.confirmingClear = false;
  if (next !== 'home') state.notice = '';

  if (next === 'boot') armBoot();
  if (next === 'report') runReport();
  if (next === 'historyReport') runCountUp((state.viewing ?? liveReport()).score);
  emit();
}

// The boot sequence runs 2.4 s; with reduced motion it holds its last frame
// and leaves at 1.6 s.
function armBoot() {
  clearTimeout(bootTimer);
  bootTimer = setTimeout(finishBoot, reducedMotion ? BOOT_REDUCED_MS : BOOT_MS);
}

// Leaves the boot screen for home — or, when the page was opened from a
// shared link, for wherever that serial belongs. The first run shows the
// introduction in between.
export function finishBoot() {
  if (introPending) {
    go('intro');
    return;
  }
  if (linkDigits === null) {
    go('home');
    return;
  }
  const digits = linkDigits;
  linkDigits = null;
  openLink(digits);
}

// The introduction's 開始 or 略過: it is shown once, then on to where the
// boot sequence was going.
export function finishIntro() {
  introPending = false;
  saveIntroSeen();
  finishBoot();
}

// A serial that arrived in the URL. When it answers a draw this browser is
// still waiting on, it is that reply: back to that receipt's serial entry.
// Otherwise it is an invitation, entered as a guest would. Either way it is
// only filled in — nothing starts until the user confirms it.
function openLink(digits) {
  const reading = Codec.decode(Codec.PREFIX + digits);
  // With the pairing server the host never types a reply in, so a link is
  // always an invitation.
  const waiting = !pairingServer && reading && state.history.find((entry) => {
    if (entry.status !== 'waiting') return false;
    const own = Codec.decode(entry.serial);
    return own !== null && sameSet(own.questions, reading.questions);
  });
  if (waiting) {
    restore(waiting);
    state.codeError = '';
    state.codeErrorAction = null;
    state.input = digits;
    go('serial');
    return;
  }
  // An invitation. Home asks first if a round of this browser's own is still out.
  go('home');
  startGuest(digits);
}

function sameSet(a, b) {
  return a.length === b.length && a.every((value, i) => value === b[i]);
}

// MARK: Flow entry points

// One round waits at a time: starting another while one is still out asks
// first, then ends the old one (see `confirmNewRound`).
export function startHost() {
  const waiting = state.history.find((entry) => entry.status === 'waiting');
  if (waiting) {
    state.confirmingNewRound = true;
    emit();
    return;
  }
  beginHost();
}

export async function confirmNewRound() {
  const waiting = state.history.find((entry) => entry.status === 'waiting');
  state.confirmingNewRound = false;
  if (waiting && !(await endRound(waiting.id))) return;
  beginHost();
}

export function cancelNewRound() {
  state.confirmingNewRound = false;
  emit();
}

function beginHost() {
  state.mode = 'host';
  state.peerCode = null;
  state.pairingId = null;
  state.notice = '';
  state.questionSet = Codec.randomQuestions();
  // A new measurement supersedes whatever was waiting.
  state.myCode = '';
  state.sent = false;
  state.copied = false;
  state.questionIndex = 0;
  state.answers = [null, null, null];
  go('calibration');
}

// Joining someone else's round while one of this browser's own is still out
// asks first, then ends it (see `confirmJoin`). `digits` come from a link.
export function startGuest(digits = null) {
  if (state.history.some((entry) => entry.status === 'waiting')) {
    joinDigits = digits;
    state.confirmingJoin = true;
    emit();
    return;
  }
  beginGuest(digits);
}

export async function confirmJoin() {
  const waiting = state.history.find((entry) => entry.status === 'waiting');
  const digits = joinDigits;
  joinDigits = null;
  state.confirmingJoin = false;
  if (waiting && !(await endRound(waiting.id))) return;
  // Something else came up while it was being ended.
  if (state.screen !== 'home') return;
  beginGuest(digits);
}

export function cancelJoin() {
  joinDigits = null;
  state.confirmingJoin = false;
  emit();
}

// Serial entry as a guest, with a link's digits filled in. Nothing starts
// until the serial is confirmed.
function beginGuest(digits = null) {
  state.mode = 'guest';
  state.peerCode = null;
  state.pairingId = null;
  state.myCode = '';
  state.sent = false;
  state.copied = false;
  state.input = digits ?? '';
  state.codeError = '';
  state.codeErrorAction = null;
  go('serial');
}

// The error line's way out: a serial that has gone stale leaves the guest
// free to start a round of their own.
export function codeErrorAction() {
  if (state.codeErrorAction !== 'startHost') return;
  // Home asks first if a round of theirs is still waiting.
  go('home');
  startHost();
}

// Host, after copying: type in the serial the other person sent back.
export function enterPeerCode() {
  state.input = '';
  state.codeError = '';
  go('serial');
}

// Whether serial entry is for the reply to a measurement already made here.
export function enteringReply() {
  return state.mode === 'host' && state.myCode !== '';
}

// Back from serial entry: a host who already measured returns to the receipt.
export function serialBack() {
  go(enteringReply() ? 'receipt' : 'home');
}

// Back from the receipt, to wherever it was opened from.
export function receiptBack() {
  go(receiptOrigin);
}

// MARK: Serial entry

export function tapKey(label) {
  if (label === 'DEL') {
    state.input = state.input.slice(0, -1);
  } else if (label === 'RND') {
    // Easter egg: a valid serial from a random stranger's soul.
    state.input = Codec.random().slice(Codec.PREFIX.length);
  } else {
    if (state.input.length >= Codec.LENGTH) return;
    state.input += label;
  }
  state.codeError = '';
  state.codeErrorAction = null;
  emit();
}

function fail(message, action = null) {
  state.codeError = message;
  state.codeErrorAction = action;
  emit();
}

export function submitCode() {
  if (state.joining) return;
  if (state.input.length < Codec.LENGTH) return fail(TEXT.errShort(Codec.LENGTH));
  const code = Codec.PREFIX + state.input;
  const reading = Codec.decode(code);
  if (!reading) return fail(TEXT.errChecksum);
  if (code === state.myCode) return fail(TEXT.errOwn);

  if (enteringReply()) {
    // Host already measured: the reply must answer the same draw.
    if (!sameSet(reading.questions, state.questionSet)) return fail(TEXT.errWrongSet);
    state.peerCode = code;
    go('report');
  } else if (pairingServer) {
    // One of this browser's own rounds, still out.
    if (state.history.some((entry) => entry.status === 'waiting' && entry.serial === code)) return fail(TEXT.errOwn);
    joinRound(code);
  } else {
    // Guest: answer whatever the host drew.
    state.peerCode = code;
    state.questionSet = reading.questions;
    state.questionIndex = 0;
    state.answers = [null, null, null];
    go('calibration');
  }
}

// The guest takes the host's round on the pairing server. Nobody else can
// while they measure; walking away gives it back (see `closeCalibration`).
const JOIN_ERRORS = {
  not_found: () => TEXT.errNotFound,
  own_code: () => TEXT.errOwn,
  used: () => TEXT.errUsed,
  gone: () => TEXT.errGone,
};

async function joinRound(code) {
  state.joining = true;
  state.codeError = '';
  emit();
  const answer = await Backend.join(code);
  heard(answer);
  state.joining = false;
  // Typed over or left while it was being checked.
  if (state.screen !== 'serial' || Codec.PREFIX + state.input !== code) {
    emit();
    return;
  }
  if (answer === null) return fail(TEXT.errOffline);
  if (!answer.ok) {
    const message = JOIN_ERRORS[answer.error]?.() ?? TEXT.errOffline;
    return fail(message, answer.error === 'gone' ? 'startHost' : null);
  }
  const reading = typeof answer.host_code === 'string' ? Codec.decode(answer.host_code) : null;
  if (!reading) return fail(TEXT.errChecksum);
  state.pairingId = answer.id;
  state.peerCode = answer.host_code;
  state.questionSet = reading.questions;
  state.questionIndex = 0;
  state.answers = [null, null, null];
  go('calibration');
}

// MARK: Calibration

// Leaving the questions. A guest gives the host's round back, so it can be
// picked up again.
export function closeCalibration() {
  if (state.mode === 'guest' && state.pairingId) {
    Backend.leave(state.pairingId);
    state.pairingId = null;
  }
  go('home');
}

export function pick(optionIndex) {
  // A second tap while the first settles is ignored. A question already
  // answered, come back to, takes a new answer.
  if (answerTimer !== null) return;
  state.answers[state.questionIndex] = optionIndex;
  const wasLast = state.questionIndex >= questions().length - 1;
  // Long enough for the selected row to read as selected before moving on.
  answerTimer = setTimeout(() => {
    answerTimer = null;
    if (wasLast) {
      go('hold');
    } else {
      state.questionIndex += 1;
      emit();
    }
  }, DUR_ADVANCE);
  emit();
}

// Back a question, to change its answer: it shows what was picked, and a pick
// moves on again. Also undoes a pick still settling.
export function previousQuestion() {
  if (state.questionIndex === 0) return;
  clearTimeout(answerTimer);
  answerTimer = null;
  state.questionIndex -= 1;
  emit();
}

// MARK: Hold

export function startHold() {
  if (state.holdPct >= 100 || state.holding) return;
  state.holding = true;
  state.dropped = false;
  clearInterval(holdTimer);
  // Sound has to be unlocked by the press itself, ahead of the click.
  if (state.shutter) Shutter.prime();

  // 50ms ticks, matching the instrument's reading cadence.
  holdTimer = setInterval(() => {
    const next = Math.min(100, state.holdPct + 100 / (state.holdSeconds * 20));
    if (next < 100) {
      state.holdPct = next;
      emit();
      return;
    }
    clearInterval(holdTimer);
    state.holdPct = 100;
    if (state.shutter) Shutter.play();
    state.holding = false;
    // The serial is minted only now, so it can carry the answers.
    state.myCode = Codec.make(
      state.questionSet,
      state.answers.map((answer) => answer ?? 0),
      state.peerCode,
    );
    state.snapshotPalette = state.palette;
    const grid = Camera.takeSnapshot();
    // With the pair photo off, nothing of the frame is kept or sent.
    state.myHeat = state.pairPhoto ? grid : null;
    state.myKey = state.pairPhoto ? Heat.newKey() : null;
    // A fresh serial hasn't been handed to anyone yet.
    state.sent = false;
    state.copied = false;
    receiptOrigin = 'home';
    if (pairingServer && state.peerCode !== null && state.pairingId) {
      // The guest finishes the host's round, and only then sees the report:
      // the host may have ended it meanwhile.
      emit();
      finishRound();
      return;
    }
    // The guest's serial goes back to the host on its own.
    if (state.peerCode !== null) {
      setUnsentReply({
        host: state.peerCode,
        guest: state.myCode,
        since: Date.now(),
        key: state.myKey,
        heat: state.myHeat,
      });
      lastSend = 0;
    }
    // With the pairing server, the host's round opens as soon as there is a
    // serial to hand out, so it is never handed out before it can be used.
    if (pairingServer && state.peerCode === null) {
      logWaiting();
      tickRelay();
    }
    emit();
    // Hold the locked reading on screen before moving on. The host gets a
    // receipt to hand out. The guest's serial is already on its way back, so
    // they go straight to the report.
    const after = state.peerCode === null ? 'receipt' : 'report';
    lockTimer = setTimeout(() => go(after), DUR_LOCK);
  }, 50);
  emit();
}

// How long the guest's locked reading waits on the server before the report
// shows anyway; the reply then keeps going in the background.
const FINISH_WAIT_MS = 2500;

async function finishRound() {
  const sending = {
    host: state.peerCode,
    guest: state.myCode,
    since: Date.now(),
    key: state.myKey,
    heat: state.myHeat,
    pairing: state.pairingId,
  };
  setUnsentReply(sending);
  lastSend = Date.now();
  const started = Date.now();
  // Settled whenever it answers, even after the report went ahead without it.
  const finishing = Backend.finish(sending.pairing, sending.guest, sending.heat ?? null)
    .then((answer) => settleFinish(sending, answer));
  const outcome = await Promise.race([
    finishing,
    new Promise((resolve) => { setTimeout(() => resolve('report'), FINISH_WAIT_MS); }),
  ]);
  // Gone on to something else while it waited.
  if (state.screen !== 'hold' || state.myCode !== sending.guest) return;
  lockTimer = setTimeout(() => {
    if (outcome === 'report') {
      go('report');
      return;
    }
    // Nothing to report: the round is over without this measurement.
    state.notice = outcome === 'ended' ? TEXT.noticeEnded : TEXT.noticeUsed;
    state.myCode = '';
    state.peerCode = null;
    state.pairingId = null;
    state.mode = 'host';
    go('home');
  }, Math.max(0, DUR_LOCK - (Date.now() - started)));
}

// What became of the guest's finished round: 'report' to show it (also while
// the answer is still out: it is retried), 'ended' when the host ended the
// round first, 'used' when someone else took it.
function settleFinish(sending, answer) {
  heard(answer);
  if (answer === null) return 'report';
  if (unsentReply === sending) setUnsentReply(null);
  if (answer.ok) {
    if (Heat.isGrid(answer.host_heat)) {
      const pair = [sending.host, sending.guest].sort().join(' × ');
      if (!attachPeerHeat(pair, answer.host_heat)) arrivedHeat = { pair, heat: answer.host_heat };
    }
    return 'report';
  }
  if (answer.error === 'ended') return 'ended';
  if (answer.error === 'used') return 'used';
  // Refused for some other reason: nothing more to send.
  return 'report';
}

export function endHold() {
  if (state.holdPct >= 100 || !state.holding) return;
  clearInterval(holdTimer);
  state.holding = false;
  state.holdPct = 0;
  state.dropped = true;
  emit();
}

// 04's close asks before dropping the measurement. A press under way stops
// without the cooled-off warning; 繼續 starts it over from 0.0s. Once the
// reading locks there is nothing left to drop.
export function askAbandon() {
  if (state.holdPct >= 100) return;
  clearInterval(holdTimer);
  state.holding = false;
  state.holdPct = 0;
  state.dropped = false;
  state.confirmingAbandon = true;
  emit();
}

export function cancelAbandon() {
  state.confirmingAbandon = false;
  emit();
}

// Dropped: the same way out as closing the questions, so a guest gives the
// host's round back.
export function confirmAbandon() {
  closeCalibration();
}

// MARK: Peer exchange

async function writeClipboard(text) {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    return copyBySelection(text);
  }
}

// The older way in, for where the clipboard API is missing or refused (an
// in-app browser, a page that isn't served securely).
function copyBySelection(text) {
  const holder = document.createElement('textarea');
  holder.value = text;
  holder.readOnly = true;
  holder.style.cssText = 'position:fixed;top:0;left:0;opacity:0;';
  document.body.append(holder);
  holder.select();
  let copied = false;
  try {
    copied = document.execCommand('copy');
  } catch {
    copied = false;
  }
  holder.remove();
  return copied;
}

// The only way out of the receipt: the serial alone, for pasting anywhere.
// Copying it counts as handing it off.
export async function copyCode() {
  const code = state.myCode;
  const written = await writeClipboard(code);
  if (state.myCode !== code) return;
  // Web only: a refused clipboard still counts as handed off. The serial is
  // on screen to copy by hand, and the wait for the reply has to start.
  state.copied = true;
  // Once the reply is in, the entry holds the pair; nothing to log.
  if (state.replyArrived === null) logWaiting();
  markHandedOff(code);
  showToast(written ? TEXT.toastCopied : TEXT.toastCopyFailed);
}

// The other way out: the share sheet, with the serial and a link that opens
// this page with it filled in. Sharing it counts as handing it off.
export async function shareCode() {
  const code = state.myCode;
  if (!(await shareSerial(code))) return;
  if (state.myCode !== code) return;
  state.copied = true;
  if (state.replyArrived === null) logWaiting();
  markHandedOff(code);
  emit();
}

// Home's 再傳一次, on a round already handed out. Without a share sheet the
// receipt has the copy button.
export function shareAgain(entry) {
  if (canShare()) {
    shareSerial(entry.serial);
  } else {
    open(entry);
  }
}

// True when it went out: closed without sharing, or refused by the browser,
// nothing did.
async function shareSerial(code) {
  const link = new URL(location.href);
  // LINE opens links in its own browser unless told otherwise; elsewhere the
  // extra parameter does nothing, and the page drops it once read.
  link.search = `?s=${code}&openExternalBrowser=1`;
  link.hash = '';
  try {
    await navigator.share({ text: TEXT.shareText(code), url: link.toString() });
    return true;
  } catch {
    return false;
  }
}

// The serial went out: home's plate stops asking to hand it out.
function markHandedOff(code) {
  const entry = state.history.find((each) => each.serial === code && each.status === 'waiting');
  if (!entry || entry.handedOff) return;
  entry.handedOff = true;
  commitHistory();
}

// MARK: Ending a round

// Home's 結束這一輪 on a waiting entry, and its confirmation.
export function askEndRound(entry) {
  state.confirmingEnd = entry.id;
  emit();
}

export function cancelEndRound() {
  state.confirmingEnd = null;
  emit();
}

export function confirmEndRound() {
  const id = state.confirmingEnd;
  state.confirmingEnd = null;
  endRound(id);
}

// The host ends a waiting round: its serial can't be used any more. False
// when it couldn't be ended: offline, or the guest finished first (the result
// is then fetched straight away).
async function endRound(id) {
  const entry = state.history.find((each) => each.id === id && each.status === 'waiting');
  if (!entry) {
    emit();
    return true;
  }
  if (pairingServer && entry.pairingId) {
    emit();
    const answer = await Backend.cancel(entry.pairingId, true);
    heard(answer);
    if (answer === null) {
      showToast(TEXT.toastOffline);
      return false;
    }
    if (!answer.ok && answer.error === 'done') {
      lastAsk = 0;
      showToast(TEXT.toastJustFinished);
      return false;
    }
  }
  // A round not yet open on the server is cancelled once it opens (see tickRelay).
  if (entry.status !== 'waiting') return true;
  entry.status = 'ended';
  entry.key = null;
  entry.heat = null;
  answeringIds.delete(entry.id);
  commitHistory();
  emit();
  return true;
}

function newId() {
  return typeof crypto.randomUUID === 'function'
    ? crypto.randomUUID()
    : `${Date.now()}-${Math.random().toString(16).slice(2)}`;
}

function commitHistory() {
  saveHistory(state.history);
}

// Logs the host's measurement: with the pairing server as soon as it locks,
// so its round can open; with the relay the first time it leaves the
// browser. Its 24 h start then.
function logWaiting() {
  if (state.history.some((entry) => entry.serial === state.myCode)) return;
  state.history.unshift({
    id: newId(),
    serial: state.myCode,
    meta: SNAPSHOT_META,
    status: 'waiting',
    sentAt: Date.now(),
    report: null,
    palette: state.snapshotPalette,
    heat: state.myHeat,
    key: state.myKey,
    filed: false,
    // The round on the pairing server, once it is open.
    pairingId: null,
    // Whether the serial has left this browser, shared or copied. Home's
    // plate tells a round still to hand out from one waiting on the guest.
    handedOff: handedOff(),
  });
  commitHistory();
  lastFile = 0;
}

// Files the finished pair at the top of the log, replacing the row that was
// waiting on it.
function recordReport() {
  const report = liveReport();
  if (arrivedHeat?.pair === report.pair) report.peerHeat = arrivedHeat.heat;
  arrivedHeat = null;
  // A host who typed the reply in can still be owed the guest's grid.
  const waited = state.history.find((entry) => entry.serial === state.myCode && entry.status === 'waiting');
  if (waited?.key && waited.filed) {
    Relay.peerHeat(waited.serial, waited.key).then((heat) => attachPeerHeat(report.pair, heat));
  }
  state.history = state.history.filter((entry) => entry.serial !== state.myCode && entry.serial !== report.pair);
  state.history.unshift({
    id: newId(),
    serial: report.pair,
    meta: SNAPSHOT_META,
    status: 'done',
    sentAt: null,
    report,
    palette: report.palette,
  });
  commitHistory();
  return report;
}

// The other side's grid came in for a report already in the log.
function attachPeerHeat(pair, heat) {
  if (!Heat.isGrid(heat)) return false;
  const entry = state.history.find((each) => each.report !== null && each.serial === pair);
  if (!entry) return false;
  if (entry.report.peerHeat === null) {
    entry.report.peerHeat = heat;
    commitHistory();
    emit();
  }
  return true;
}

// A log row or the home plate. Waiting picks up at the receipt, unread opens
// 06, done reopens 08c; expired goes nowhere.
export function open(entry) {
  if (entry.status === 'waiting') {
    if (!restore(entry)) return;
    go('receipt');
  } else if (entry.status === 'unread' && entry.report) {
    entry.status = 'done';
    commitHistory();
    go('report', entry.report);
  } else if (entry.status === 'done' && entry.report) {
    go('historyReport', entry.report);
  }
}

// Back to a waiting receipt: still to hand out, or waiting for the reply. The
// serial carries the draw and the answers, so they come back out of it.
function restore(entry) {
  const reading = Codec.decode(entry.serial);
  if (!reading) return false;
  state.mode = 'host';
  state.myCode = entry.serial;
  state.peerCode = null;
  state.questionSet = reading.questions;
  state.answers = reading.answers.slice();
  state.snapshotPalette = entry.palette;
  state.myHeat = entry.heat;
  state.myKey = entry.key;
  state.sent = entry.handedOff;
  state.copied = false;
  // Picked up from the log or from home's plate; back returns there.
  receiptOrigin = state.screen === 'history' ? 'history' : 'home';
  return true;
}

// MARK: Relay

// How often a waiting serial asks the relay: briskly while its receipt is on
// screen, slowly from anywhere else.
const ASK_ON_RECEIPT_MS = 5000;
const ASK_ELSEWHERE_MS = 20_000;
const RESEND_MS = 10_000;
// The relay's clock and this device's needn't agree to the second.
const CLOCK_SLACK_MS = 10 * 60 * 1000;
const HEAT_TRIES = 3;

function setUnsentReply(reply) {
  unsentReply = reply;
  saveUnsentReply(reply);
}

// Whether the pairing server answered: null is no answer (offline, or it is
// down); anything else, even a refusal, means it can be reached.
function heard(answer) {
  const offline = answer === null;
  if (state.offline === offline) return;
  state.offline = offline;
  emit();
}

// 網路不穩's 重試: everything waiting on the server goes now, instead of at
// the next turn of the background timers. A sign-in that failed waits only
// as long as it would for a pressed button.
export function retryNow() {
  if (!pairingServer) return;
  Backend.hurry();
  lastFile = 0;
  lastAsk = 0;
  lastSend = 0;
  tickRelay();
}

// Runs once a second: pushes a guest's reply out, and asks after the host's
// waiting serials.
function tickRelay() {
  const now = Date.now();

  if (unsentReply?.pairing && !sendingReply && now - lastSend >= RESEND_MS) {
    lastSend = now;
    const sending = unsentReply;
    if (pairingServer) {
      sendingReply = true;
      Backend.finish(sending.pairing, sending.guest, sending.heat ?? null)
        .then((answer) => settleFinish(sending, answer))
        .finally(() => {
          sendingReply = false;
        });
    } else {
      // Set up through the pairing server, which has since been switched off.
      setUnsentReply(null);
    }
  } else if (unsentReply && now - lastSend >= RESEND_MS) {
    lastSend = now;
    const sending = unsentReply;
    Relay.send(sending.host, sending.guest, sending.key ?? null, sending.heat ?? null).then(({ settled, heat }) => {
      if (Heat.isGrid(heat)) {
        const pair = [sending.host, sending.guest].sort().join(' × ');
        if (!attachPeerHeat(pair, heat)) arrivedHeat = { pair, heat };
      }
      if (settled && unsentReply === sending) setUnsentReply(null);
    });
  }

  const waiting = state.history.filter((entry) => entry.status === 'waiting');

  const unfiled = waiting.filter((entry) => (pairingServer || entry.key) && !entry.filed);
  if (unfiled.length > 0 && !filing && now - lastFile >= RESEND_MS) {
    lastFile = now;
    filing = true;
    Promise.all(
      unfiled.slice(0, 3).map(async (entry) => {
        if (pairingServer) {
          await openRound(entry);
          return;
        }
        if (!(await Relay.file(entry.serial, entry.key, entry.heat))) return;
        entry.filed = true;
        commitHistory();
      }),
    ).finally(() => {
      filing = false;
    });
  }

  if (pairingServer) {
    askServer(waiting, now);
    return;
  }

  if (waiting.length === 0 || asking) return;
  const shown = state.screen === 'receipt' ? waiting.find((entry) => entry.serial === state.myCode) : undefined;
  if (now - lastAsk < (shown ? ASK_ON_RECEIPT_MS : ASK_ELSEWHERE_MS)) return;
  lastAsk = now;
  asking = true;
  // The one on screen, or else the newest few.
  const entries = shown ? [shown] : waiting.slice(0, 3);
  Promise.all(
    entries.map(async (entry) => {
      const reply = await Relay.reply(entry.serial);
      if (!reply) return;
      // The guest's grid comes with it, for this host's key. A fetch that
      // fails is tried again on the next few asks before the report goes
      // ahead without it.
      let peerHeat = null;
      if (entry.key && entry.filed) {
        peerHeat = await Relay.peerHeat(entry.serial, entry.key);
        if (peerHeat === undefined) {
          const tries = (heatTries.get(entry.id) ?? 0) + 1;
          heatTries.set(entry.id, tries);
          if (tries < HEAT_TRIES) return;
          peerHeat = null;
        }
      }
      heatTries.delete(entry.id);
      receive(reply, entry, peerHeat);
    }),
  ).finally(() => {
    asking = false;
  });
}

// Opens a waiting entry's round on the pairing server. A serial someone else
// has open already is minted again, while it is still only on this screen.
async function openRound(entry) {
  const answer = await Backend.create(entry.serial, entry.heat);
  heard(answer);
  if (answer === null) return;
  if (answer.ok) {
    entry.pairingId = answer.id;
    entry.filed = true;
    commitHistory();
    emit();
    // Ended while it was opening.
    if (entry.status !== 'waiting') Backend.cancel(answer.id);
    return;
  }
  const reading = Codec.decode(entry.serial);
  if (answer.error === 'code_taken' && reading && entry.serial === state.myCode && !handedOff()) {
    const fresh = Codec.make(reading.questions, reading.answers, entry.serial);
    entry.serial = fresh;
    state.myCode = fresh;
    commitHistory();
    lastFile = 0;
    emit();
    return;
  }
  // Can't be opened: nobody will be able to answer it.
  entry.status = 'expired';
  commitHistory();
  emit();
}

// Asks the pairing server after the waiting rounds: the one on screen
// briskly, the rest slowly.
function askServer(waiting, now) {
  const open = waiting.filter((entry) => entry.filed && entry.pairingId);
  if (open.length === 0 || asking) return;
  const shown = state.screen === 'receipt' ? open.find((entry) => entry.serial === state.myCode) : undefined;
  if (now - lastAsk < (shown ? ASK_ON_RECEIPT_MS : ASK_ELSEWHERE_MS)) return;
  lastAsk = now;
  asking = true;
  const entries = shown ? [shown] : open.slice(0, 3);
  Promise.all(
    entries.map(async (entry) => {
      const answer = await Backend.status(entry.pairingId);
      heard(answer);
      if (answer === null || entry.status !== 'waiting') return;
      const status = answer.ok ? answer.status : 'expired';
      if (status === 'done') {
        if (typeof answer.guest_code !== 'string') return;
        const at = Date.parse(answer.finished_at);
        receive({ guest: answer.guest_code, at: Number.isNaN(at) ? undefined : at }, entry, answer.guest_heat ?? null);
        answeringIds.delete(entry.id);
        return;
      }
      if (status === 'cancelled' || status === 'expired') {
        entry.status = status === 'cancelled' ? 'ended' : 'expired';
        answeringIds.delete(entry.id);
        commitHistory();
        emit();
        return;
      }
      // Waiting, or the guest is measuring: the receipt says which.
      const was = answeringIds.has(entry.id);
      if (status === 'answering') answeringIds.add(entry.id);
      else answeringIds.delete(entry.id);
      if (was !== answeringIds.has(entry.id)) emit();
    }),
  ).finally(() => {
    asking = false;
  });
}

// A reply came back through the relay: the waiting entry becomes the finished
// pair, unread. On its own receipt, that turns 05a into 05b.
function receive(reply, entry, peerHeat = null) {
  if (entry.status !== 'waiting' || !state.history.includes(entry)) return;
  const host = entry.serial;
  // Same checks as typing it in on 02, plus: it can't predate the serial.
  const own = Codec.decode(host);
  const theirs = Codec.decode(reply.guest);
  if (!own || !theirs || reply.guest === host || !sameSet(own.questions, theirs.questions)) return;
  if (entry.sentAt !== null && typeof reply.at === 'number' && reply.at < entry.sentAt - CLOCK_SLACK_MS) return;

  const report = {
    ...computeReport(host, reply.guest, own.questions),
    palette: entry.palette,
    heat: entry.heat,
    peerHeat: Heat.isGrid(peerHeat) ? peerHeat : null,
  };
  entry.serial = report.pair;
  entry.status = 'unread';
  entry.sentAt = null;
  entry.report = report;
  // The grid lives on the report now, and the key has done its work.
  entry.heat = null;
  entry.key = null;
  commitHistory();
  if (state.screen === 'receipt' && state.myCode === host) state.replyArrived = entry.id;
  emit();
}

// 05b's button: straight to the report that just came in.
export function openArrivedReply() {
  const entry = state.history.find((candidate) => candidate.id === state.replyArrived);
  if (entry) open(entry);
}

// A serial is good for 24 h. Past that, a waiting entry can't be picked up again.
function expireStale() {
  const now = Date.now();
  let changed = false;
  for (const entry of state.history) {
    if (entry.status === 'waiting' && entry.sentAt !== null && now >= entry.sentAt + VALID_FOR) {
      entry.status = 'expired';
      changed = true;
    }
  }
  if (changed) commitHistory();
}

// MARK: Report

// 06 shows the report it was opened with, or records this exchange's. Jumping
// straight here from the debug index has no pair to record.
function runReport() {
  if (state.viewing === null) {
    state.viewing = state.myCode !== '' && state.peerCode !== null ? recordReport() : liveReport();
  }
  runCountUp(state.viewing.score);
}

// Count the percentage up over ~26 frames, eased out; the bars start filling
// 90ms in.
function runCountUp(target) {
  state.barsOn = false;
  state.scoreAnim = 0;
  if (reducedMotion) {
    state.barsOn = true;
    state.scoreAnim = null;
    return;
  }
  let t = 0;
  let elapsed = 0;
  clearInterval(scoreTimer);
  scoreTimer = setInterval(() => {
    elapsed += 34;
    if (elapsed >= 90) state.barsOn = true;
    t += 1 / 26;
    if (t >= 1) {
      clearInterval(scoreTimer);
      state.scoreAnim = null;
    } else {
      state.scoreAnim = Math.round(target * (1 - (1 - t) ** 3));
    }
    emit();
  }, 34);
}

export function askAgain() {
  state.confirming = true;
  emit();
}

export function cancelAgain() {
  state.confirming = false;
  emit();
}

// 06's 再測一次: a new round as the one who measures first, straight into
// the questions. Home asks first if a round of theirs is still waiting.
export function again() {
  state.myCode = '';
  state.peerCode = null;
  state.mode = 'host';
  state.questionIndex = 0;
  state.answers = [null, null, null];
  state.input = '';
  state.confirming = false;
  go('home');
  startHost();
}

// The exported image went out: shared, saved or downloaded.
export function markShared() {
  if (state.screen !== 'report' && state.screen !== 'historyReport') return;
  state.shared = true;
  emit();
}

// MARK: Settings

function commitSettings() {
  saveSettings({
    palette: state.palette,
    holdSeconds: state.holdSeconds,
    shutter: state.shutter,
    pairPhoto: state.pairPhoto,
  });
}

export function setPalette(palette) {
  state.palette = palette;
  Camera.setPalette(palette);
  commitSettings();
  emit();
}

export function setHoldSeconds(seconds) {
  state.holdSeconds = seconds;
  commitSettings();
  emit();
}

// Turning the shutter on plays it once, so you know what you turned on.
export function setShutter(on) {
  state.shutter = on;
  if (on) Shutter.play();
  commitSettings();
  emit();
}

// Applies from the next measurement on; one already taken keeps what it had.
export function setPairPhoto(on) {
  state.pairPhoto = on;
  commitSettings();
  emit();
}

export function factoryReset() {
  Object.assign(state, FACTORY_SETTINGS);
  Camera.setPalette(state.palette);
  commitSettings();
  showToast(TEXT.toastReset);
}

// 08's 清空紀錄: asks first, there is no getting the log back.
export function askClear() {
  state.confirmingClear = true;
  emit();
}

export function cancelClear() {
  state.confirmingClear = false;
  emit();
}

export function clearHistory() {
  state.confirmingClear = false;
  // Rounds still out can't be answered once they are gone from here.
  for (const entry of state.history) {
    if (pairingServer && entry.status === 'waiting' && entry.pairingId) Backend.cancel(entry.pairingId);
  }
  state.history = [];
  commitHistory();
  showToast(TEXT.toastCleared);
}

// MARK: Toast

function showToast(message) {
  clearTimeout(toastTimer);
  state.toast = message;
  toastTimer = setTimeout(() => {
    state.toast = '';
    emit();
  }, DUR_TOAST);
  emit();
}
