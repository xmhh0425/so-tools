export const ALLOW_RULE_ID = 100;
export const RESOURCE_TYPES = [
  'main_frame', 'sub_frame', 'stylesheet', 'script', 'image', 'font',
  'object', 'xmlhttprequest', 'ping', 'csp_report', 'media', 'websocket',
  'webtransport', 'webbundle', 'other',
];

export const REASONS = {
  disabled: '网络保护已关闭，允许网页联网',
  timed: '网络保护已暂停，允许网页联网',
  session: '已暂停，Chrome 重启后恢复',
  starting: '正在确认当前 WiFi',
  protected_network: '已连接受限制的 WiFi',
  other_network: '已确认连接其他 WiFi',
  location_required: '请在 So Tools 中允许读取 WiFi 名称',
  location_denied: 'So Tools 的定位权限未开启',
  location_disabled: 'macOS 定位服务未开启',
  wifi_off: 'WiFi 已关闭，保持阻断',
  no_wifi: '没有可读取的 WiFi 连接',
  ssid_unavailable: '无法确认 WiFi 名称，保持阻断',
  network_changing: '网络正在切换，等待重新确认',
  sleeping: '电脑休眠，等待唤醒后重新确认',
  helper_missing: 'So Tools 尚未启动',
  helper_stopped: 'So Tools 已退出，请打开网络设置以恢复检测',
  helper_stale: 'So Tools 的网络状态已过期',
  host_disconnected: '与 So Tools 的连接已断开',
  heartbeat_timeout: 'So Tools 未及时响应',
  invalid_message: '收到无效的网络状态',
  invalid_policy: '网络策略文件无效',
  rule_error: '请求规则更新失败，请检查扩展',
};

export function allowRule() {
  return {
    id: ALLOW_RULE_ID, priority: 100, action: {type: 'allow'},
    condition: {urlFilter: '*', resourceTypes: RESOURCE_TYPES},
  };
}

export function validateSnapshot(message, policy, now = Date.now()) {
  const unknown = reason => ({verdict: 'unknown', reason, ssids: []});
  if (!message || message.protocolVersion !== 1 ||
      typeof message.hostInstance !== 'string' || !message.hostInstance ||
      !Number.isSafeInteger(message.sequence) || message.sequence < 1 ||
      !Number.isFinite(message.sentAtMs) ||
      now - message.sentAtMs > policy.heartbeatTimeoutMs ||
      message.sentAtMs - now > 1000 ||
      !['allow', 'blocked', 'unknown'].includes(message.verdict) ||
      !Array.isArray(message.ssids) ||
      !message.ssids.every(name => typeof name === 'string' && name.length > 0)) {
    return unknown('invalid_message');
  }
  const extra = message.blockedSSIDs ?? [];
  if (!Array.isArray(extra) || !extra.every(name => typeof name === 'string' && name.length)) {
    return unknown('invalid_message');
  }
  const blockedSSIDs = [...new Set([...policy.blockedSSIDs, ...extra])];
  const ssids = [...new Set(message.ssids)];
  if (message.verdict !== 'allow') {
    return {verdict: message.verdict, reason: Object.hasOwn(REASONS, message.reason) ? message.reason : 'invalid_message', ssids, blockedSSIDs};
  }
  // Independently check the protected SSIDs instead of trusting an allow flag alone.
  if (!ssids.length || !Number.isFinite(message.helperAgeMs) ||
      message.helperAgeMs < 0 || message.helperAgeMs > policy.heartbeatTimeoutMs) {
    return unknown('invalid_message');
  }
  if (ssids.some(name => blockedSSIDs.includes(name))) {
    return {verdict: 'blocked', reason: 'protected_network', ssids, blockedSSIDs};
  }
  return {verdict: 'allow', reason: 'other_network', ssids, blockedSSIDs};
}

export function applyProtection(snapshot, message, session, now = Date.now()) {
  const remaining = message.untilMs - now;
  const timed = message.mode === 'timed' && Number.isSafeInteger(message.untilMs) &&
    remaining > 0 && remaining <= 3601000;
  const forSession = message.mode === 'session' && message.session === session;
  const bypass = message.mode === 'disabled' || timed || forSession;
  return {
    ...snapshot,
    mode: bypass ? message.mode : 'enabled',
    untilMs: timed ? message.untilMs : null,
    verdict: bypass ? 'allow' : snapshot.verdict,
    reason: bypass ? message.mode : snapshot.reason,
  };
}

// All changes run serially; a newer deny always follows an already-started allow.
// Intermediate queued states are skipped, so an old allow cannot run after a newer deny.
export function createRuleController(dnr, onApplied) {
  let generation = 0;
  let appliedAllow = null;
  let chain = Promise.resolve();
  return {
    set(snapshot) {
      const current = ++generation;
      chain = chain.catch(() => {}).then(async () => {
        if (current !== generation) return;
        const shouldAllow = snapshot.verdict === 'allow';
        try {
          if (appliedAllow !== shouldAllow) {
            await dnr.updateSessionRules({
              removeRuleIds: [ALLOW_RULE_ID],
              addRules: shouldAllow ? [allowRule()] : [],
            });
            appliedAllow = shouldAllow;
          }
          if (current === generation) await onApplied({...snapshot, rulesApplied: true});
        } catch (error) {
          appliedAllow = null;
          // A rejected update does not prove an earlier allow was removed.
          try {
            await dnr.updateSessionRules({removeRuleIds: [ALLOW_RULE_ID], addRules: []});
            appliedAllow = false;
          } catch (_) {}
          if (current !== generation) return;
          await onApplied({
            ...snapshot, verdict: 'unknown', reason: 'rule_error',
            rulesApplied: appliedAllow === false, error: String(error),
          });
        }
      });
      return chain;
    },
    idle() { return chain; },
  };
}
