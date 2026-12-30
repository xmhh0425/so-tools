import {createRuleController, validateSnapshot, REASONS} from './guard.js';

const HOST = 'com.local.chrome_wifi_guard';
let policy;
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
  const allowed = snapshot.verdict === 'allow' && snapshot.rulesApplied;
  const text = snapshot.reason === 'rule_error' ? '!' : allowed ? '通' : '停';
  const color = snapshot.reason === 'rule_error' ? '#9c2b77' : allowed ? '#237a4d' :
    snapshot.verdict === 'blocked' ? '#b53732' : '#9b630e';
  await Promise.allSettled([
    chrome.storage.session.set({status: visibleState}),
    chrome.action.setBadgeText({text}),
    chrome.action.setBadgeBackgroundColor({color}),
    chrome.action.setTitle({title: `Laver WiFi Guard：${REASONS[snapshot.reason] || snapshot.reason}`}),
  ]);
}

const controller = createRuleController(chrome.declarativeNetRequest, display);
const deny = reason => controller.set({verdict: 'unknown', reason, ssids: []});

function reconnect() {
  clearTimeout(reconnectTimer);
  reconnectTimer = setTimeout(connect, reconnectDelay);
  reconnectDelay = Math.min(reconnectDelay * 2, 30000);
}

function connect() {
  reconnectTimer = undefined;
  if (port) return;
  const epoch = ++connection;
  lastHeartbeat = 0;
  lastSequence = 0;
  hostInstance = null;
  try {
    const native = chrome.runtime.connectNative(HOST);
    port = native;
    native.onMessage.addListener(message => {
      if (epoch !== connection || port !== native) return;
      const snapshot = validateSnapshot(message, policy);
      // Reject replayed or reordered messages even on the same native connection.
      if (hostInstance !== null && (message.hostInstance !== hostInstance || message.sequence <= lastSequence)) {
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
      void controller.set(snapshot);
    });
    native.onDisconnect.addListener(() => {
      // Reading lastError consumes Chrome's diagnostic without treating it as state.
      const diagnostic = chrome.runtime.lastError?.message;
      if (diagnostic) console.warn('WiFi Guard native connection:', diagnostic);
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
    respond({...visibleState, blockedSSIDs: policy?.blockedSSIDs || ['ZYQ']});
  } else if (message?.type === 'setup') {
    try { port?.postMessage({type: 'open_setup'}); respond({ok: Boolean(port)}); }
    catch (_) { respond({ok: false}); }
  } else if (message?.type === 'recheck') {
    void deny('network_changing');
    try { port?.postMessage({type: 'refresh'}); } catch (_) {}
    respond({ok: true});
  }
});

chrome.alarms.onAlarm.addListener(alarm => {
  if (alarm.name === 'guard-watchdog' && policy) watchdog();
});

async function start() {
  // Revoke any previous in-session allow before querying the helper.
  await deny('starting');
  policy = await (await fetch(chrome.runtime.getURL('policy.json'))).json();
  if (!Array.isArray(policy.blockedSSIDs) || !policy.blockedSSIDs.length ||
      policy.heartbeatTimeoutMs < 2000 || policy.heartbeatTimeoutMs > 15000) {
    throw new Error('Invalid guard policy');
  }
  await chrome.alarms.create('guard-watchdog', {periodInMinutes: 0.5});
  setInterval(watchdog, 1000);
  connect();
}

start().catch(error => {
  console.error('WiFi Guard startup:', error);
  void deny('invalid_message');
});
