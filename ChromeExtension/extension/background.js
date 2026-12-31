import {applyProtection, createRuleController, validateSnapshot, REASONS} from './guard.js';

const HOST = 'com.local.chrome_wifi_guard';
let policy;
let session;
let expiryTimer;
const pending = new Map();
let port = null;
let connection = 0;
let lastHeartbeat = 0;
let lastSequence = 0;
let hostInstance = null;
let reconnectTimer;
let reconnectDelay = 1000;
let visibleState = {verdict: 'unknown', reason: 'starting', ssids: [], rulesApplied: false};

async function display(snapshot) {
  visibleState = {...snapshot, updatedAtMs: Date.now()};
  if (snapshot.helperInstance && Number.isSafeInteger(snapshot.revision)) {
    try {
      port?.postMessage({
        type: 'rules_applied', session, mode: snapshot.mode, helperInstance: snapshot.helperInstance, revision: snapshot.revision,
        verdict: snapshot.verdict, applied: snapshot.rulesApplied && snapshot.reason !== 'rule_error',
      });
    } catch (_) { /* onDisconnect revokes the session rule. */ }
  }
  const allowed = snapshot.verdict === 'allow' && snapshot.rulesApplied;
  const bypass = allowed && snapshot.mode && snapshot.mode !== 'enabled';
  const text = bypass ? (snapshot.mode === 'disabled' ? '关' : '暂') : snapshot.reason === 'rule_error' ? '!' : allowed ? '通' : '停';
  const color = bypass ? '#566688' : snapshot.reason === 'rule_error' ? '#9c2b77' : allowed ? '#237a4d' :
    snapshot.verdict === 'blocked' ? '#b53732' : '#9b630e';
  await Promise.allSettled([
    chrome.storage.session.set({status: visibleState}),
    chrome.action.setBadgeText({text}),
    chrome.action.setBadgeBackgroundColor({color}),
    chrome.action.setTitle({title: `So Tools · ${REASONS[snapshot.reason] || snapshot.reason}`}),
  ]);
}

const controller = createRuleController(chrome.declarativeNetRequest, display);
const deny = reason => controller.set({verdict: 'unknown', reason, ssids: []});

// Only a valid native heartbeat can authorize an override of the WiFi verdict.
function applyStatus(snapshot, message) {
  clearTimeout(expiryTimer);
  const state = applyProtection(snapshot, message, session);
  if (state.mode === 'timed') {
    expiryTimer = setTimeout(() => {
      void deny('network_changing');
      try { port?.postMessage({type: 'refresh'}); } catch (_) { /* reconnect on disconnect */ }
    }, state.untilMs - Date.now());
  }
  return controller.set({
    ...state, helperInstance: message.helperInstance, revision: message.revision,
  });
}

function reconnect() {
  clearTimeout(reconnectTimer);
  reconnectTimer = setTimeout(connect, reconnectDelay);
  reconnectDelay = Math.min(reconnectDelay * 2, 30000);
}

function connect() {
  reconnectTimer = undefined;
  if (port) return;
  const epoch = ++connection;
  lastHeartbeat = Date.now();
  lastSequence = 0;
  hostInstance = null;
  try {
    const native = chrome.runtime.connectNative(HOST);
    port = native;
    native.postMessage({type: 'browser_session', session});
    native.onMessage.addListener(message => {
      if (epoch !== connection || port !== native) return;
      const snapshot = validateSnapshot(message, policy);
      // Reject replayed or reordered messages even on the same native connection.
      if (hostInstance !== null && (message?.hostInstance !== hostInstance || message.sequence <= lastSequence)) {
        void deny('invalid_message');
        return;
      }
      if (snapshot.reason === 'invalid_message') {
        void deny('invalid_message');
        return;
      }
      hostInstance = message.hostInstance;
      lastSequence = message.sequence;
      lastHeartbeat = Date.now();
      reconnectDelay = 1000;
      const applied = applyStatus(snapshot, message);
      const finish = pending.get(message.reply?.requestId);
      if (finish) void applied.then(() => finish(message.reply.ok && visibleState.reason !== 'rule_error'));
    });
    native.onDisconnect.addListener(() => {
      // Reading lastError consumes Chrome's diagnostic without treating it as state.
      const diagnostic = chrome.runtime.lastError?.message;
      if (diagnostic) console.warn('So Tools native connection:', diagnostic);
      if (epoch !== connection || port !== native) return;
      port = null;
      lastHeartbeat = 0;
      void deny('host_disconnected');
      reconnect();
    });
  } catch (_) {
    port = null;
    void deny('host_disconnected');
    reconnect();
  }
}

function watchdog() {
  if (lastHeartbeat && Date.now() - lastHeartbeat > policy.heartbeatTimeoutMs) {
    lastHeartbeat = 0;
    void deny('heartbeat_timeout');
    // Drop a stuck host connection so a fresh process can re-establish it.
    const stale = port;
    port = null;
    ++connection;
    stale?.disconnect();
    reconnect();
  }
  if (!port && !reconnectTimer) connect();
}

chrome.runtime.onMessage.addListener((message, _sender, respond) => {
  if (message?.type === 'status') {
    respond({...visibleState, blockedSSIDs: visibleState.blockedSSIDs ?? policy?.blockedSSIDs ?? []});
  } else if (message?.type === 'protection') {
    if (!port || !['enable', 'disable', '15m', '1h', 'session'].includes(message.action)) {
      respond({ok: false});
      return;
    }
    const requestId = crypto.randomUUID();
    const finish = ok => {
      if (!pending.delete(requestId)) return;
      clearTimeout(timer);
      respond({ok});
    };
    const timer = setTimeout(() => finish(false), 5000);
    pending.set(requestId, finish);
    try { port.postMessage({type: 'protection', action: message.action, requestId}); }
    catch (_) { finish(false); }
    return true;
  } else if (message?.type === 'setup') {
    try { port?.postMessage({type: 'open_setup'}); respond({ok: Boolean(port)}); }
    catch (_) { respond({ok: false}); }
  } else if (message?.type === 'recheck') {
    void deny('network_changing');
    try { port?.postMessage({type: 'refresh'}); respond({ok: Boolean(port)}); }
    catch (_) { respond({ok: false}); }
  }
});

chrome.alarms.onAlarm.addListener(alarm => {
  if (alarm.name === 'guard-watchdog' && policy) watchdog();
});

async function start() {
  // Revoke any previous in-session allow before querying the helper.
  await deny('starting');
  // Session storage survives worker restarts and clears on browser restart.
  session = (await chrome.storage.session.get('browserSession')).browserSession ?? crypto.randomUUID();
  await chrome.storage.session.set({browserSession: session});
  policy = await (await fetch(chrome.runtime.getURL('policy.json'))).json();
  if (policy.version !== 1 || !Array.isArray(policy.blockedSSIDs) || !policy.blockedSSIDs.length ||
      !policy.blockedSSIDs.every(name => typeof name === 'string' && name.length) ||
      !Number.isFinite(policy.heartbeatTimeoutMs) ||
      policy.heartbeatTimeoutMs < 2000 || policy.heartbeatTimeoutMs > 15000) {
    throw new Error('Invalid guard policy');
  }
  await chrome.alarms.create('guard-watchdog', {periodInMinutes: 0.5});
  setInterval(watchdog, 1000);
  connect();
}

start().catch(error => {
  console.error('So Tools startup:', error);
  policy = null;
  void deny('invalid_policy');
});
