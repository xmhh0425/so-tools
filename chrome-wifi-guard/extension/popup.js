import {REASONS} from './guard.js';
const el = id => document.getElementById(id);
async function refresh() {
  try {
    const state = await chrome.runtime.sendMessage({type: 'status'});
    document.body.dataset.state = state.reason === 'rule_error' ? 'error' : state.verdict;
    el('verdict').textContent = state.reason === 'rule_error' ? '需要检查' :
      !state.rulesApplied ? '正在检查' :
      state.verdict === 'allow' && state.rulesApplied ? '允许网页联网' : '已阻止新请求';
    el('reason').textContent = REASONS[state.reason] || '状态尚未确认';
    el('ssid').textContent = state.ssids?.join('、') || '未确认';
    el('blocked').textContent = state.blockedSSIDs.join('、') || '未读取';
    chrome.extension.isAllowedIncognitoAccess(allowed => {
      el('incognito').textContent = allowed ? '已允许扩展运行' : '未受保护：需在扩展详情启用';
    });
  } catch (_) {
    document.body.dataset.state = 'error';
    el('verdict').textContent = '无法读取状态';
    el('reason').textContent = '请在扩展管理页检查 So Tools。';
  }
}

async function sendAction(type) {
  el('feedback').hidden = true;
  try {
    const result = await chrome.runtime.sendMessage({type});
    if (result?.ok) {
      await refresh();
      return;
    }
  } catch (_) { /* Show the same recovery instructions for a disconnected host. */ }
  el('feedback').textContent = '请打开 So Tools，在「扩展管理」中检查本机消息通道。';
  el('feedback').hidden = false;
}

el('recheck').addEventListener('click', () => sendAction('recheck'));
el('setup').addEventListener('click', () => sendAction('setup'));
chrome.storage.onChanged.addListener(() => { void refresh(); });
void refresh();
