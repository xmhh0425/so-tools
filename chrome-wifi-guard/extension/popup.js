import {REASONS} from './guard.js';
const el = id => document.getElementById(id);
async function refresh() {
  try {
    const state = await chrome.runtime.sendMessage({type: 'status'});
    el('verdict').textContent = state.reason === 'rule_error' ? '需要检查' :
      state.verdict === 'allow' && state.rulesApplied ? '允许网页联网' : '已阻止新请求';
    el('reason').textContent = REASONS[state.reason] || '状态尚未确认';
    el('ssid').textContent = state.ssids?.join('、') || '未确认';
    el('blocked').textContent = state.blockedSSIDs.join('、');
    chrome.extension.isAllowedIncognitoAccess(allowed => {
      el('incognito').textContent = allowed ? '已允许扩展运行' : '未受保护：需在扩展详情启用';
    });
  } catch (_) {
    el('verdict').textContent = '无法读取状态';
    el('reason').textContent = '请在扩展管理页检查 Laver WiFi Guard。';
  }
}
el('recheck').addEventListener('click', async () => {
  await chrome.runtime.sendMessage({type: 'recheck'});
  await refresh();
});
el('setup').addEventListener('click', async () => {
  const result = await chrome.runtime.sendMessage({type: 'setup'});
  if (!result?.ok) el('reason').textContent = '请从“应用程序”打开 Chrome WiFi Guard。';
});
chrome.storage.onChanged.addListener(() => { void refresh(); });
void refresh();
