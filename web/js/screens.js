// The ten screens. Layout and wording follow soul-match-meter/Screens/*.swift
// and the components in soul-match-meter/Design/IRComponents.swift.
//
// Each screen is a function returning `{ el, update?, destroy? }`: `el` is
// built once when the screen opens, `update` patches it when the model
// changes, `destroy` drops whatever the screen set going.

import { INTRO, SCREEN_NAMES, TEXT } from './content.js';
import { deliver, renderReport } from './export.js';
import * as model from './model.js';
import { PALETTES, cssStops } from './palette.js';
import { LENGTH, PREFIX } from './serial-codec.js';
import { HOLD_OPTIONS } from './storage.js';

const { state } = model;

// MARK: DOM helpers

function h(tag, props = {}, ...children) {
  const el = document.createElement(tag);
  for (const [key, value] of Object.entries(props)) {
    if (value === null || value === undefined || value === false) continue;
    if (key === 'class') el.className = value;
    else if (key.startsWith('on')) el.addEventListener(key.slice(2), value);
    else el.setAttribute(key, value === true ? '' : value);
  }
  el.append(...children.flat().filter((child) => child !== null && child !== undefined && child !== false));
  return el;
}

// Takes the focus when it opens (see main.js), so a keyboard or a screen
// reader starts from its top.
function screen(name, ...children) {
  return h('div', { class: `screen ${name}`, role: 'group', 'aria-label': SCREEN_NAMES[name], tabindex: '-1' }, ...children);
}

function chip(text, variant = '') {
  return h('div', { class: `chip ${variant}`.trim() }, text);
}

function button(title, action, primary = false) {
  return h('button', { class: `btn press${primary ? ' primary' : ''}`, type: 'button', onclick: action }, title);
}

// 32 tall and only as wide as its label.
function smallButton(title, action) {
  return h('button', { class: 'btn small press', type: 'button', onclick: action }, title);
}

function iconButton(glyph, label, action) {
  return h('button', { class: `icon-btn press ${glyph}`, type: 'button', 'aria-label': label, onclick: action });
}

function toast(message, tone = '', blink = false) {
  const slow = blink && tone !== 'error' ? ' slow' : '';
  return h('div', { class: `toast ${tone}${blink ? ` blink${slow}` : ''}`.trim(), role: 'status' }, message);
}

function spacer() {
  return h('div', { class: 'spacer' });
}

// Puts a question over the screen `el`, with a way back and a way on. The way
// back has the focus, and Esc takes it; nothing behind the question answers
// until it closes. Returns the function that closes it.
function openDialog(el, title, note, keepLabel, onKeep, goLabel, onGo) {
  const opener = document.activeElement;
  const behind = Array.from(el.children);
  const keep = button(keepLabel, onKeep);
  const overlay = h(
    'div',
    {
      class: 'overlay',
      // Focusable, so a click beside the question doesn't take Esc away.
      tabindex: '-1',
      onkeydown: (event) => {
        if (event.key !== 'Escape') return;
        event.preventDefault();
        onKeep();
      },
    },
    h(
      'div',
      {
        class: 'dialog',
        role: 'alertdialog',
        'aria-modal': 'true',
        'aria-label': title,
        'aria-describedby': note && 'dialog-note',
      },
      h('h2', { class: 'dialog-title' }, title),
      note && h('p', { class: 'dialog-note', id: 'dialog-note' }, note),
      h('div', { class: 'dialog-actions' }, keep, button(goLabel, onGo, true)),
    ),
  );
  for (const each of behind) each.inert = true;
  el.append(overlay);
  keep.focus();
  return () => {
    overlay.remove();
    for (const each of behind) each.inert = false;
    // Back to the button that asked, if it is still there.
    if (el.contains(opener)) opener.focus();
    else el.focus({ preventScroll: true });
  };
}

// 網路不穩，重試中, and a way to try now instead of at the next turn of the
// background retries.
function offlineRow() {
  return h(
    'div',
    { class: 'row offline-row' },
    toast(TEXT.offlineRetrying, 'error', true),
    smallButton(TEXT.offlineRetry, () => model.retryNow()),
  );
}

// Where the model's passing toast lands on a screen. Returns the slot and
// the function that keeps it current.
function toastSlot() {
  const slot = h('div', { class: 'row' });
  let shown = null;
  const update = () => {
    if (state.toast === shown) return;
    shown = state.toast;
    const line = shown ? toast(shown) : null;
    if (line) line.style.flex = '1';
    slot.replaceChildren(...(line ? [line] : []));
    slot.hidden = !line;
  };
  update();
  return { slot, update };
}

// MARK: 00 · BOOT — three beats in 2.4 s, or one tap to skip. Heat sources
// surface at random, a full ramp sweeps up while the name types itself out,
// then the ramp line under it collapses and the instrument hands over.

const BOOT_RAMP = ['#1560B8', '#2DD4D8', '#7FD44E', '#E8F06A', '#F2F4F8', '#E24A2B', '#FFF2C8'];
const BOOT_SECOND_LINE = 'METER · IR';

function randomBetween(low, high) {
  return low + Math.floor(Math.random() * (high - low + 1));
}

function boot({ reducedMotion }) {
  const timers = [];
  const later = (ms, action) => timers.push(setTimeout(action, ms));

  // One radial heat source: a random spot, size and ramp colour, fading to a
  // colour two stops colder at its rim.
  const blobs = Array.from({ length: 40 }, () => {
    const i = randomBetween(0, BOOT_RAMP.length - 1);
    const size = randomBetween(120, 340);
    const blob = h('i', { class: 'boot-blob' });
    blob.style.left = `${randomBetween(0, 100)}%`;
    blob.style.top = `${randomBetween(0, 100)}%`;
    blob.style.width = `${size}px`;
    blob.style.height = `${size}px`;
    blob.style.background = `radial-gradient(circle, ${BOOT_RAMP[i]} 0%, ${BOOT_RAMP[Math.max(0, i - 2)]} 45%, rgb(10 26 110 / 0) 72%)`;
    return blob;
  });

  const typed = h('span');
  const el = h(
    'div',
    { class: 'screen boot', 'data-stage': '1', onclick: () => model.finishBoot() },
    h('div', { class: 'boot-heat' }, blobs),
    h('div', { class: 'boot-dim' }),
    h('div', { class: 'boot-sweep' }),
    h('div', { class: 'scanlines' }),
    h(
      'div',
      { class: 'boot-name' },
      h(
        'div',
        { class: 'plate' },
        h('div', { class: 'boot-title', 'aria-label': 'SOUL MATCH METER · IR' }, 'SOUL MATCH\n', typed, h('i', { class: 'boot-cursor' })),
        h('div', { class: 'boot-line' }),
        h('div', { class: 'boot-sub' }, '靈魂配對測量儀'),
      ),
    ),
  );
  const stage = (n) => { el.dataset.stage = String(n); };

  if (reducedMotion) {
    // The finished frame, held; the model leaves for 01 at 1.6 s.
    blobs.forEach((blob) => blob.classList.add('on'));
    typed.textContent = BOOT_SECOND_LINE;
    stage(3);
    return { el };
  }

  // One heat source every 52 ms.
  blobs.forEach((blob, index) => later(52 * (index + 1), () => blob.classList.add('on')));
  later(800, () => stage(2));
  // Type the second line, one character every 70 ms.
  const chars = Array.from(BOOT_SECOND_LINE);
  chars.forEach((_, index) => {
    later(800 + 70 * (index + 1), () => { typed.textContent = chars.slice(0, index + 1).join(''); });
  });
  const settled = 800 + 70 * chars.length + 100;
  later(settled, () => stage(3));
  later(settled + 400, () => stage(4));

  return { el, destroy: () => timers.forEach(clearTimeout) };
}

// MARK: 01 · HOME — the standby viewfinder. Two ways in: measure yourself, or
// enter a peer serial.

// 01b / 01c — the newest exchange still in flight, one tap from where it left
// off: info while it waits (to be handed out, or on the reply), success once
// the reply is in. A round that ran out is plain plate, data only: nothing to
// pick up, the button under it starts over.
function pendingPlate(entry) {
  const waiting = entry.status === 'waiting';
  const expired = entry.status === 'expired';
  let label = TEXT.pendingUnread;
  if (waiting) label = entry.handedOff ? TEXT.pendingWaiting : TEXT.pendingUnsent;
  if (expired) label = TEXT.pendingExpired;
  let hint = TEXT.hintUnread;
  if (waiting) hint = entry.handedOff ? TEXT.hintWaiting : TEXT.hintUnsent;
  const inner = h(
    'div',
    { class: 'pending-inner' },
    h(
      'div',
      { class: 'pending-text' },
      h('span', { class: 'pending-serial' }, entry.serial),
      h('span', { class: 'pending-label' }, label),
    ),
    waiting && h('span', { class: 'pending-hours' }, TEXT.hoursLeft(model.hoursLeft(entry))),
    !expired && h('i', { class: 'triangle', 'aria-hidden': 'true' }),
  );
  if (expired) return h('div', { class: 'pending expired' }, inner);
  return h(
    'button',
    {
      class: `pending press${waiting ? '' : ' unread'}`,
      type: 'button',
      title: hint,
      onclick: () => model.open(entry),
    },
    inner,
  );
}

// MARK: First run — who measures first and what the serial is for, a card at
// a time. Shown once, before home; 略過 or the last card's 開始 moves on.

function intro() {
  let index = 0;
  const count = chip('', 's');
  const number = h('div', { class: 'intro-number' });
  const title = h('div', { class: 'panel-title' });
  const note = h('div', { class: 'panel-note' });
  const last = () => index === INTRO.length - 1;
  const next = button('', () => {
    if (last()) {
      model.finishIntro();
      return;
    }
    index += 1;
    show();
  }, true);
  function show() {
    const card = INTRO[index];
    count.textContent = TEXT.introChip(index + 1, INTRO.length);
    number.textContent = String(index + 1).padStart(2, '0');
    title.textContent = card.title;
    note.textContent = card.note;
    next.textContent = last() ? TEXT.introDone : TEXT.introNext;
  }
  show();

  const el = screen(
    'intro',
    h(
      'div',
      { class: 'hud' },
      h('div', { class: 'row' }, count, spacer(), smallButton(TEXT.introSkip, () => model.finishIntro())),
      spacer(),
      h('div', { class: 'plate intro-card', 'aria-live': 'polite' }, number, title, note),
      next,
    ),
  );
  return { el };
}

function home() {
  const plateSlot = h('div', { class: 'pending-slot' });
  const offlineSlot = h('div', { class: 'pending-slot' });
  const noticeSlot = h('div', { class: 'row' });
  let shownPlate = null;
  let shownOffline = null;
  let shownNotice = null;
  let shownDialog = null;
  let closeDialog = null;
  const update = () => {
    const entry = model.plate();
    const plate = entry ? `${entry.id}:${entry.status}:${entry.handedOff}:${model.hoursLeft(entry)}` : '';
    if (plate !== shownPlate) {
      shownPlate = plate;
      plateSlot.replaceChildren(...(entry ? [
        pendingPlate(entry),
        // A round still out can be sent again or ended from here; one that
        // ran out starts over with someone else.
        entry.status === 'waiting' && h(
          'div',
          { class: 'row home-tools' },
          spacer(),
          entry.handedOff && smallButton(TEXT.shareAgain, () => model.shareAgain(entry)),
          smallButton(TEXT.endRound, () => model.askEndRound(entry)),
        ),
        entry.status === 'expired' && h(
          'div',
          { class: 'row' },
          spacer(),
          smallButton(TEXT.measureAgain, () => model.startHost()),
        ),
      ].filter(Boolean) : []));
      plateSlot.hidden = !entry;
    }
    const offline = model.retrying();
    if (offline !== shownOffline) {
      shownOffline = offline;
      offlineSlot.replaceChildren(...(offline ? [offlineRow()] : []));
      offlineSlot.hidden = !offline;
    }
    if (state.notice !== shownNotice) {
      shownNotice = state.notice;
      const line = shownNotice ? toast(shownNotice, 'info') : null;
      if (line) line.style.flex = '1';
      noticeSlot.replaceChildren(...(line ? [line] : []));
      noticeSlot.hidden = !line;
    }
    let want = null;
    if (state.confirmingEnd) want = 'end';
    else if (state.confirmingNewRound) want = 'new';
    else if (state.confirmingJoin) want = 'join';
    if (want !== shownDialog) {
      shownDialog = want;
      closeDialog?.();
      closeDialog = null;
      if (want === 'end') {
        closeDialog = openDialog(
          el,
          TEXT.confirmEndTitle,
          TEXT.confirmEndNote,
          TEXT.confirmKeep,
          () => model.cancelEndRound(),
          TEXT.confirmEndYes,
          () => model.confirmEndRound(),
        );
      } else if (want === 'new') {
        closeDialog = openDialog(
          el,
          TEXT.confirmNewTitle,
          TEXT.confirmNewNote,
          TEXT.confirmKeep,
          () => model.cancelNewRound(),
          TEXT.confirmNewYes,
          () => model.confirmNewRound(),
        );
      } else if (want === 'join') {
        closeDialog = openDialog(
          el,
          TEXT.confirmJoinTitle,
          TEXT.confirmJoinNote,
          TEXT.confirmKeep,
          () => model.cancelJoin(),
          TEXT.confirmJoinYes,
          () => model.confirmJoin(),
        );
      }
    }
  };

  const el = screen(
    'home',
    h(
      'div',
      { class: 'hud' },
      h(
        'div',
        { class: 'row' },
        chip('36.4 °C', 'hot'),
        spacer(),
        h('div', { class: 'row pair' }, chip('MAX 36.4 °C', 's'), chip('MIN 16.5 °C', 's')),
      ),
      h(
        'div',
        { class: 'row home-tools' },
        spacer(),
        smallButton(TEXT.homeSettings, () => model.go('settings')),
        smallButton(TEXT.homeHistory, () => model.go('history')),
      ),
      plateSlot,
      offlineSlot,
      noticeSlot,
      spacer(),
      button(TEXT.homeStart, () => model.startHost(), true),
      button(TEXT.homeHaveSerial, () => model.startGuest()),
    ),
  );
  update();
  return { el, update };
}

// MARK: 02 · SERIAL — six digits (the last one is a check digit) and one
// error line.

// Null is the gap beside 0.
const KEYS = ['1', '2', '3', '4', '5', '6', '7', '8', '9', null, '0', 'DEL'];

function serial() {
  const value = h('div', { class: 'serial-value' });
  const errorSlot = h('div', { class: 'row' });
  const actionSlot = h('div', { class: 'row' });
  const confirm = button(TEXT.serialConfirm, () => model.submitCode(), true);
  let shownError = null;

  const update = () => {
    value.textContent = PREFIX + state.input.padEnd(LENGTH, '_');
    value.setAttribute('aria-label', PREFIX + state.input);
    if (state.codeError !== shownError) {
      shownError = state.codeError;
      // A fresh element per message, so the blink starts over.
      const line = shownError ? toast(shownError, 'error', true) : null;
      if (line) line.style.flex = '1';
      errorSlot.replaceChildren(...(line ? [line] : []));
      errorSlot.hidden = !line;
    }
    // A stale serial offers to start a round of their own instead.
    const offer = Boolean(state.codeError) && state.codeErrorAction === 'startHost';
    if (offer !== !actionSlot.hidden) {
      actionSlot.replaceChildren(...(offer ? [spacer(), smallButton(TEXT.serialStartHost, () => model.codeErrorAction())] : []));
      actionSlot.hidden = !offer;
    }
    confirm.textContent = state.joining ? TEXT.serialChecking : TEXT.serialConfirm;
    confirm.disabled = state.joining;
  };
  actionSlot.hidden = true;
  update();

  // No text field, so no system keyboard; a hardware one still works.
  const onKey = (event) => {
    if (event.metaKey || event.ctrlKey || event.altKey) return;
    if (/^[0-9]$/.test(event.key)) model.tapKey(event.key);
    else if (event.key === 'Backspace') model.tapKey('DEL');
    else if (event.key === 'Enter' && !(event.target instanceof HTMLButtonElement)) model.submitCode();
    else return;
    event.preventDefault();
  };
  document.addEventListener('keydown', onKey);

  const el = screen(
    'serial',
    h(
      'div',
      { class: 'hud' },
      h('div', { class: 'row' }, iconButton('back', TEXT.back, () => model.serialBack())),
      h(
        'div',
        { class: 'plate' },
        h('div', { class: 'serial-title' }, TEXT.serialTitle),
        value,
      ),
      errorSlot,
      actionSlot,
      spacer(),
      h(
        'div',
        { class: 'keypad' },
        KEYS.map((key) => (key === null ? h('span') : h(
          'button',
          {
            class: `key press${key.length > 1 ? ' word' : ''}`,
            type: 'button',
            'aria-label': key === 'DEL' ? TEXT.keyDelete : key,
            onclick: () => model.tapKey(key),
          },
          key,
        ))),
      ),
      confirm,
    ),
  );
  return { el, update, destroy: () => document.removeEventListener('keydown', onKey) };
}

// MARK: 03 · CALIB — three questions with no correct answer.

function calibration() {
  const fill = h('i');
  const card = h('div', { class: 'row' });
  const options = h('div', { class: 'options' });
  // Back a question, to change its answer. Kept in place on the first one,
  // so the track doesn't shift.
  const back = iconButton('back', TEXT.previousQuestion, () => model.previousQuestion());
  let shownIndex = -1;

  const update = () => {
    const all = model.questions();
    const index = Math.min(state.questionIndex, all.length - 1);
    const question = all[index];
    fill.style.width = `${((index + 1) / all.length) * 100}%`;
    back.style.visibility = index > 0 ? '' : 'hidden';

    if (index !== shownIndex) {
      shownIndex = index;
      // A fresh card per question, so each one rises in on its own.
      const plate = h(
        'div',
        { class: 'plate question', tabindex: '-1' },
        h('div', { class: 'question-no' }, String(index + 1).padStart(2, '0')),
        h('div', { class: 'question-text' }, question.text),
      );
      plate.style.flex = '1';
      // The answer or the back button that led here is going away: the focus
      // moves on to the question.
      const held = options.contains(document.activeElement) || document.activeElement === back;
      card.replaceChildren(plate);
      options.replaceChildren(
        ...question.options.map((label, optionIndex) => button(label, () => model.pick(optionIndex))),
      );
      if (held) plate.focus({ preventScroll: true });
    }
    // The chosen option turns white-hot.
    Array.from(options.children).forEach((option, optionIndex) => {
      option.classList.toggle('primary', state.answers[state.questionIndex] === optionIndex);
    });
  };
  update();

  const track = h('div', { class: 'track' }, fill);
  fill.style.transition = 'width var(--dur-hover) var(--ease-hud)';

  const el = screen(
    'calibration',
    h(
      'div',
      { class: 'hud' },
      h('div', { class: 'row calib-top' }, back, track, iconButton('close', TEXT.close, () => model.closeCalibration())),
      card,
      spacer(),
      options,
    ),
  );
  return { el, update };
}

// MARK: 04 · HOLD — a few seconds of contact. Let go and the reading cools to 0.0s.

function hold() {
  const temp = chip('', 'hot');
  const status = chip('', 'xs');
  const seconds = h('div', { class: 'big-value' });
  const unit = h('div', { class: 'big-unit' });
  const crosshair = h('div', { class: 'crosshair', 'aria-hidden': 'true' }, h('i'));
  const droppedSlot = h('div', { class: 'row' });
  const marker = h('i', { class: 'scale-marker' });
  const target = h('div', { class: 'hold-target', role: 'button', tabindex: '0' });
  const wrap = h('div', { class: 'hold-wrap' }, h('i', { class: 'hold-ring' }), target);
  // Dropping the measurement asks first. Gone once the reading locks.
  const close = iconButton('close', TEXT.close, () => model.askAbandon());
  let shownDropped = false;
  let closeDialog = null;

  // Pressing is the whole interaction. Lifting, leaving the target or having
  // the touch taken away all let go.
  target.addEventListener('pointerdown', (event) => {
    if (event.button !== 0) return;
    event.preventDefault();
    model.startHold();
  });
  for (const type of ['pointerup', 'pointercancel', 'pointerleave']) {
    target.addEventListener(type, () => model.endHold());
  }
  // A long press must not open the callout menu, the magnifier or a selection.
  for (const type of ['contextmenu', 'selectstart', 'dragstart']) {
    target.addEventListener(type, (event) => event.preventDefault());
  }
  target.addEventListener('keydown', (event) => {
    if (event.key !== ' ' && event.key !== 'Enter') return;
    event.preventDefault();
    if (!event.repeat) model.startHold();
  });
  target.addEventListener('keyup', (event) => {
    if (event.key === ' ' || event.key === 'Enter') model.endHold();
  });
  target.addEventListener('blur', () => model.endHold());

  const update = () => {
    const locked = state.holdPct >= 100;
    const fraction = model.holdFraction();
    const phase = state.holding ? 'RISING' : (locked ? 'LOCKED' : 'IDLE');

    temp.textContent = `${model.liveTemperature().toFixed(1)} °C`;
    status.textContent = `${locked ? 'DONE' : 'MEASURING'}\nHOLD`;
    seconds.textContent = `${(fraction * state.holdSeconds).toFixed(1)}s`;
    unit.textContent = `/ ${state.holdSeconds.toFixed(1)}s · ${phase}`;
    crosshair.classList.toggle('locked', locked);
    close.style.visibility = locked ? 'hidden' : '';
    wrap.classList.toggle('holding', state.holding);
    target.textContent = locked ? TEXT.holdLocked : (state.holding ? TEXT.holdHolding : TEXT.holdIdle);
    // The marker rides up the 230px ramp, centred on its 12px height.
    marker.style.transform = `translateY(${Math.max(0, 230 * (1 - Math.round(fraction * 100) / 100) - 6)}px)`;

    if (state.dropped !== shownDropped) {
      shownDropped = state.dropped;
      const line = shownDropped ? toast(TEXT.holdDropped, 'error', true) : null;
      if (line) line.style.flex = '1';
      droppedSlot.replaceChildren(...(line ? [line] : []));
      droppedSlot.hidden = !line;
    }

    if (state.confirmingAbandon && !closeDialog) {
      closeDialog = openDialog(
        el,
        TEXT.abandonTitle,
        null,
        TEXT.abandonNo,
        () => model.cancelAbandon(),
        TEXT.abandonYes,
        () => model.confirmAbandon(),
      );
    } else if (!state.confirmingAbandon && closeDialog) {
      closeDialog();
      closeDialog = null;
    }
  };
  droppedSlot.hidden = true;

  const el = screen(
    'hold',
    h(
      'div',
      { class: 'hud fixed' },
      h('div', { class: 'row top' }, temp, spacer(), status, close),
      h('div', { class: 'big' }, seconds, unit),
      h('div', { class: 'crosshair-area' }, crosshair),
      droppedSlot,
      wrap,
      h('div', { class: 'row' }, chip('x 1', 's'), spacer(), chip('ε = 0.80', 's')),
    ),
    h('div', { class: 'scale', 'aria-hidden': 'true' }, marker, h('div', { class: 'scale-ramp' })),
  );
  update();
  return { el, update };
}

// MARK: 05 · RECEIPT — the host's snapshot. The only paper surface in the system.

function receipt() {
  const actions = h('div', { class: 'receipt-actions' });

  let shown = null;
  let buttons = {};
  const update = () => {
    const handedOff = model.handedOff();
    const arrived = state.replyArrived !== null;
    const answering = !arrived && model.answering();
    const opening = !arrived && model.opening();
    // The server isn't answering: that says more than how the round stood.
    const retrying = !arrived && model.retrying();
    // Rebuilt only when something on it changes, so a blinking line keeps
    // its rhythm through the polling.
    const signature = `${handedOff}|${arrived}|${answering}|${opening}|${retrying}|${state.toast}`;
    if (signature === shown) return;
    shown = signature;
    // The result comes to the host on its own: there is no reply to type in.
    const next = arrived && button(TEXT.receiptNextArrived, () => model.openArrivedReply(), true);
    const after = handedOff || arrived;
    // Sharing sends the serial with a link; copying, the serial alone.
    const share = model.canShare() && (after
      ? button(TEXT.receiptShareAgain, () => model.shareCode())
      : button(TEXT.receiptShare, () => model.shareCode(), true));
    const copy = after || share
      ? button(after ? TEXT.receiptCopyAgain : TEXT.receiptCopy, () => model.copyCode())
      : button(TEXT.receiptCopy, () => model.copyCode(), true);

    // Rebuilt under the focus: the same button gets it back.
    const held = Object.keys(buttons).find((each) => buttons[each] === document.activeElement);
    actions.replaceChildren(
      ...[
        state.toast && toast(state.toast),
        arrived && toast(TEXT.receiptArrived, 'success'),
        retrying && offlineRow(),
        !retrying && answering && toast(TEXT.receiptAnswering, 'info', true),
        !retrying && opening && toast(TEXT.receiptOpening, 'info', true),
        !retrying && !arrived && !answering && !opening && handedOff && toast(TEXT.receiptWaiting, 'info', true),
        // Handing the serial off comes first. After it, those step down and
        // the next step, if any, takes the white-hot button.
        share,
        copy,
        next,
      ].filter(Boolean),
    );
    buttons = { share, copy, next };
    if (held) (buttons[held] || copy).focus();
  };
  update();

  const el = screen(
    'receipt',
    h(
      'div',
      { class: 'hud' },
      h(
        'div',
        { class: 'row' },
        iconButton('back', TEXT.back, () => model.receiptBack()),
        spacer(),
        h('div', { class: 'row pair' }, chip('SNAPSHOT SAVED', 's'), chip(model.imageNumber(), 's')),
      ),
      h(
        'div',
        { class: 'receipt-card' },
        h('div', { class: 'receipt-band' }),
        h('div', { class: 'receipt-serial' }, state.myCode),
        h(
          'div',
          { class: 'receipt-rows' },
          model.receiptRows().map((row) => h('div', { class: 'receipt-row' }, row.key, h('b', {}, row.value))),
        ),
        h('div', { class: 'receipt-foot' }, TEXT.receiptFootnote),
      ),
      spacer(),
      actions,
    ),
  );
  return { el, update };
}

// MARK: 06 · REPORT — a completely unfounded percentage, reported with confidence.
// 08c reuses it for a finished report reopened from the log: back to the log
// instead of a retest.

function report({ archived = false, reducedMotion = false } = {}) {
  const shown = state.viewing ?? model.liveReport();
  const score = h('div', { class: 'big-value score-value' });
  // Space for the final number is reserved so the count-up doesn't push the
  // right-hand plate around.
  score.style.minWidth = `calc(${String(shown.score).length}ch - ${String(shown.score).length * 2}px)`;

  const bars = shown.metrics.map((metric) => {
    const value = h('span', { class: 'metric-value' });
    const fill = h('i');
    const el = h(
      'div',
      { class: 'metric' },
      h('div', { class: 'metric-head' }, h('span', { class: 'metric-label' }, metric.key), value),
      h('div', { class: 'track', 'aria-hidden': 'true' }, fill),
    );
    return { el, value, fill, metric };
  });

  // The image is drawn ahead of the tap: a share sheet only opens straight
  // from one, with no waiting in between. It waits out the count-up first,
  // and is drawn again if the other side's frame comes in after it.
  const drawImage = (wait) => new Promise((resolve) => { setTimeout(resolve, wait); })
    .then(() => renderReport(shown, model.reportFrames(shown, archived)))
    .catch(() => null);
  let drawnPeer = shown.peerHeat;
  let image = drawImage(reducedMotion ? 0 : 1000);
  let exporting = false;
  const exportButton = button(TEXT.reportExport, async () => {
    if (exporting) return;
    exporting = true;
    try {
      const blob = await image;
      if (blob && await deliver(blob)) model.markShared();
    } finally {
      exporting = false;
    }
  });

  const header = archived
    ? h('div', { class: 'row' }, iconButton('back', TEXT.back, () => model.go('history')), spacer(), chip(shown.pair, 'xs'))
    : h('div', { class: 'row top' }, chip('MATCH REPORT', 's'), spacer(), chip(shown.pair, 'xs'));

  // The guest's finished round hasn't reached the server yet.
  const offlineSlot = h('div', { class: 'pending-slot' });
  let shownOffline = null;

  let closeDialog = null;
  const el = screen(
    'report',
    h(
      'div',
      { class: 'hud' },
      header,
      spacer(),
      h(
        'div',
        { class: 'report-grid' },
        h(
          'div',
          { class: 'score', role: 'img', 'aria-label': TEXT.scoreLabel(shown.score) },
          h('div', { class: 'score-inner' }, score, h('span', { class: 'score-unit' }, '%')),
        ),
        h('div', { class: 'plate report-detail' }, h('h1', { class: 'report-title' }, shown.title), bars.map((bar) => bar.el)),
      ),
      spacer(),
      offlineSlot,
      exportButton,
      !archived && button(TEXT.reportAgain, () => model.askAgain(), true),
    ),
  );

  const update = () => {
    if (shown.peerHeat !== drawnPeer) {
      drawnPeer = shown.peerHeat;
      image = drawImage(0);
    }
    const offline = !archived && model.replyStuck();
    if (offline !== shownOffline) {
      shownOffline = offline;
      offlineSlot.replaceChildren(...(offline ? [offlineRow()] : []));
      offlineSlot.hidden = !offline;
    }
    exportButton.textContent = state.shared ? TEXT.reportExported : TEXT.reportExport;
    score.textContent = String(state.scoreAnim ?? shown.score);
    for (const bar of bars) {
      bar.value.textContent = state.barsOn ? bar.metric.value : '0%';
      bar.fill.style.width = state.barsOn ? `${bar.metric.amount * 100}%` : '0';
    }
    if (state.confirming && !closeDialog) {
      closeDialog = openDialog(
        el,
        TEXT.confirmTitle,
        null,
        TEXT.confirmNo,
        () => model.cancelAgain(),
        TEXT.confirmYes,
        () => model.again(),
      );
    } else if (!state.confirming && closeDialog) {
      closeDialog();
      closeDialog = null;
    }
  };
  update();

  return { el, update };
}

// MARK: 07 · SETUP — none of these change the result. They just feel good to adjust.

// A row of options under one white line; the chosen one is white-hot.
function segmented(label, options, title, onSelect) {
  const buttons = options.map((option) => h(
    'button',
    { class: 'segment', type: 'button', onclick: () => onSelect(option) },
    title(option),
  ));
  const el = h('div', { class: 'segmented', role: 'group', 'aria-label': label }, buttons);
  const update = (selection) => {
    buttons.forEach((each, index) => {
      const on = options[index] === selection;
      each.classList.toggle('on', on);
      each.setAttribute('aria-pressed', String(on));
    });
  };
  return { el, update };
}

// A Chinese title over its mono code, with the control on the right.
function settingRow(title, code, control) {
  return h(
    'div',
    { class: 'setting-row' },
    h('div', { class: 'setting-name' }, h('span', { class: 'setting-title' }, title), h('span', { class: 'setting-code' }, code)),
    spacer(),
    control,
  );
}

function settings() {
  const palette = segmented(
    TEXT.settingPalette,
    PALETTES.map((each) => each.id),
    (id) => PALETTES.find((each) => each.id === id).label,
    (id) => model.setPalette(id),
  );
  const holdTime = segmented(TEXT.settingHold, HOLD_OPTIONS, TEXT.holdOption, (seconds) => model.setHoldSeconds(seconds));
  // Not a sliding switch: a square key that flips between a white-hot ON and
  // an OFF on the plate.
  const shutter = h('button', {
    class: 'toggle',
    type: 'button',
    role: 'switch',
    'aria-label': TEXT.settingShutter,
    onclick: () => model.setShutter(!state.shutter),
  });
  const pairPhoto = h('button', {
    class: 'toggle',
    type: 'button',
    role: 'switch',
    'aria-label': TEXT.settingPairPhoto,
    onclick: () => model.setPairPhoto(!state.pairPhoto),
  });
  const passing = toastSlot();

  const update = () => {
    palette.update(state.palette);
    holdTime.update(state.holdSeconds);
    shutter.textContent = state.shutter ? TEXT.toggleOn : TEXT.toggleOff;
    shutter.classList.toggle('on', state.shutter);
    shutter.setAttribute('aria-checked', String(state.shutter));
    pairPhoto.textContent = state.pairPhoto ? TEXT.toggleOn : TEXT.toggleOff;
    pairPhoto.classList.toggle('on', state.pairPhoto);
    pairPhoto.setAttribute('aria-checked', String(state.pairPhoto));
    passing.update();
  };
  update();

  const el = screen(
    'settings',
    h(
      'div',
      { class: 'hud' },
      h('div', { class: 'row' }, iconButton('back', TEXT.back, () => model.go('home')), spacer(), chip(TEXT.settingsChip, 's')),
      h(
        'div',
        { class: 'plate' },
        h('div', { class: 'panel-title' }, TEXT.settingsTitle),
        h('div', { class: 'panel-note' }, TEXT.settingsNote),
        h('div', { class: 'panel-note muted' }, TEXT.settingsDisclaimer),
      ),
      h(
        'div',
        { class: 'setting-rows' },
        settingRow(TEXT.settingPalette, 'PALETTE', palette.el),
        settingRow(TEXT.settingHold, 'HOLD TIME', holdTime.el),
        settingRow(TEXT.settingShutter, 'SHUTTER', shutter),
        settingRow(TEXT.settingPairPhoto, 'PAIR PHOTO', pairPhoto),
      ),
      h('div', { class: 'plate' }, h('div', { class: 'panel-note muted' }, TEXT.settingPairPhotoNote)),
      spacer(),
      passing.slot,
      button(TEXT.settingsReset, () => model.factoryReset()),
    ),
  );
  return { el, update };
}

// MARK: 08 · LOG — every snapshot kept on this browser, until it is cleared.

function logState(entry) {
  switch (entry.status) {
    case 'waiting': return TEXT.stateWaiting;
    case 'unread': return TEXT.stateUnread;
    case 'expired': return TEXT.stateExpired;
    case 'ended': return TEXT.stateEnded;
    // Done entries saved before reports were kept have no score to show.
    default: return entry.report ? TEXT.stateScore(entry.report.score) : TEXT.statePaired;
  }
}

// Thumbnail, serial (or pair) and when it was measured, then the state. A row that opens
// something is outlined and points onward; waiting and unread rows also carry
// their semantic marker. Expired rows are plain plate: data only.
function logRow(entry) {
  const openable = model.canOpen(entry);
  const scored = entry.status === 'done' && entry.report !== null;
  const thumb = h('i', { class: 'log-thumb', 'aria-hidden': 'true' });
  thumb.style.background = `linear-gradient(to top, ${cssStops(entry.palette)})`;

  const inner = h(
    'div',
    { class: `log-inner ${entry.status}` },
    thumb,
    h(
      'div',
      { class: 'log-text' },
      h('span', { class: 'log-serial' }, entry.serial),
      h('span', { class: 'log-meta' }, entry.meta),
    ),
    h('span', { class: `log-state${scored ? ' mono' : ''}${scored || entry.status === 'unread' ? ' strong' : ''}` }, logState(entry)),
    openable && h('i', { class: 'triangle', 'aria-hidden': 'true' }),
  );
  if (!openable) return h('div', { class: 'log-row' }, inner);
  return h(
    'button',
    {
      class: 'log-row open press',
      type: 'button',
      title: entry.status === 'waiting' ? TEXT.hintWaiting : TEXT.hintUnread,
      onclick: () => model.open(entry),
    },
    inner,
  );
}

function history() {
  const count = chip('', 's');
  const body = h('div', { class: 'log-body' });
  const passing = toastSlot();
  let shown = null;
  let shownDialog = null;
  let closeDialog = null;

  const update = () => {
    passing.update();
    // Clearing also ends a round still out, so the question says so.
    const waiting = state.history.some((entry) => entry.status === 'waiting');
    const note = !state.confirmingClear ? null : waiting ? TEXT.confirmClearNoteWaiting : TEXT.confirmClearNote;
    if (note !== shownDialog) {
      shownDialog = note;
      closeDialog?.();
      closeDialog = note && openDialog(
        el,
        TEXT.confirmClearTitle,
        note,
        TEXT.confirmKeep,
        () => model.cancelClear(),
        TEXT.confirmClearYes,
        () => model.clearHistory(),
      );
    }
    const signature = state.history.map((entry) => `${entry.id}:${entry.status}`).join(',');
    if (signature === shown) return;
    shown = signature;
    count.textContent = TEXT.historyCount(state.history.length);

    if (state.history.length === 0) {
      body.replaceChildren(
        h(
          'div',
          { class: 'log-empty' },
          h(
            'div',
            { class: 'plate' },
            h('div', { class: 'empty-state' }, h('i', { 'aria-hidden': 'true' }), TEXT.historyCount(0)),
            h('div', { class: 'panel-title' }, TEXT.historyEmptyTitle),
            h('div', { class: 'panel-note' }, TEXT.historyEmptyNote),
          ),
          button(TEXT.historyFirst, () => model.startHost(), true),
        ),
        // Clearing the log lands here, so its confirmation does too.
        passing.slot,
      );
    } else {
      body.replaceChildren(
        h('div', { class: 'log-list' }, state.history.map(logRow)),
        spacer(),
        passing.slot,
        button(TEXT.historyClear, () => model.askClear()),
      );
    }
  };
  update();

  const el = screen(
    'history',
    h(
      'div',
      { class: 'hud' },
      h('div', { class: 'row' }, iconButton('back', TEXT.back, () => model.go('home')), spacer(), count),
      body,
    ),
  );
  return { el, update };
}

export const SCREENS = {
  boot,
  intro,
  home,
  serial,
  calibration,
  hold,
  receipt,
  report,
  settings,
  history,
  historyReport: (options) => report({ ...options, archived: true }),
};

// MARK: Thermal field presets — FieldPreset in soul-match-meter/Design/IRTheme.swift.
// `live` screens share one field, the camera feed, and only arriving from a
// non-live screen pulls focus. The stills stand in wherever there is no feed.

export const FIELDS = {
  boot: null,
  // A still, not the feed: the cards are for reading, not aiming.
  intro: { image: 'ir-scene', midStop: 46 },
  home: { image: 'ir-scene', midStop: 46, live: true },
  serial: { image: 'ir-scene-empty', midStop: 44, live: true },
  calibration: { image: 'ir-scene-solo', midStop: 46, live: true },
  hold: { image: 'ir-scene-face', midStop: 44, live: true },
  receipt: { image: 'ir-scene-face', midStop: 44 },
  // This side's reading over the peer's still.
  report: { image: 'ir-scene-face', midStop: 44, peer: 'ir-scene-solo' },
  settings: { image: 'ir-scene-target', midStop: 46, live: true },
  history: { image: 'ir-scene-empty', midStop: 44, live: true },
  // A past report from the log: the same two stills.
  historyReport: { image: 'ir-scene-face', midStop: 44, peer: 'ir-scene-solo' },
};

// MARK: Debug index — development-only jump list (`?debug=1`), mirroring the
// app's ScreenIndexSheet.

const INDEX = [
  ['boot', '00', '開機動畫', 'BOOT'],
  ['intro', '00b', '第一次使用說明', 'GUIDE'],
  ['home', '01', '待機觀景窗', 'HOME'],
  ['serial', '02', '輸入對方序號', 'SERIAL'],
  ['calibration', '03', '校正問題 ×3', 'CALIB'],
  ['hold', '04', '按住測量', 'HOLD'],
  ['receipt', '05', '快照收據', 'RECEIPT'],
  ['report', '06', '配對報告', 'REPORT'],
  ['settings', '07', '設定（全是假的）', 'SETUP'],
  ['history', '08', '歷史紀錄／空狀態', 'LOG'],
  ['historyReport', '08c', '紀錄 · 配對報告', 'LOG'],
];

export function debugIndex(container) {
  let sheet = null;
  const close = () => {
    sheet?.remove();
    sheet = null;
  };
  container.append(h(
    'button',
    {
      class: 'index-btn',
      type: 'button',
      onclick: () => {
        if (sheet) return close();
        sheet = h(
          'div',
          { class: 'index-sheet' },
          h('div', { class: 'index-head' }, `SCREEN INDEX · ${INDEX.length} 頁`),
          INDEX.map(([name, no, label, tag]) => h(
            'button',
            {
              class: `index-row${state.screen === name ? ' on' : ''}`,
              type: 'button',
              onclick: () => {
                close();
                model.go(name);
              },
            },
            no,
            h('b', {}, label),
            tag,
          )),
        );
        container.append(sheet);
      },
    },
    'INDEX',
  ));
}
