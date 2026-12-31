import test from 'node:test';
import assert from 'node:assert/strict';
import {applyProtection, createRuleController, validateSnapshot, ALLOW_RULE_ID} from '../extension/guard.js';

const policy = {blockedSSIDs: ['ZYQ'], heartbeatTimeoutMs: 8000};
const time = 100000;
const good = {protocolVersion: 1, hostInstance: 'test', sequence: 1, sentAtMs: time,
  verdict: 'allow', ssids: ['Home'], helperAgeMs: 0};

test('unidentified and stale states never allow', () => {
  for (const change of [{ssids: []}, {helperAgeMs: 8001}, {sentAtMs: time - 8001},
    {sentAtMs: time + 1001}, {protocolVersion: 2}, {ssids: [null]},
    {sequence: 0}, {helperAgeMs: undefined}]) {
    assert.equal(validateSnapshot({...good, ...change}, policy, time).verdict, 'unknown');
  }
});

test('protected WiFi takes precedence, including simultaneous interfaces', () => {
  assert.equal(validateSnapshot(good, policy, time).verdict, 'allow');
  assert.equal(validateSnapshot({...good, ssids: ['Home', 'ZYQ']}, policy, time).verdict, 'blocked');
  assert.equal(validateSnapshot({...good, verdict: 'unknown', reason: 'location_denied'}, policy, time).verdict, 'unknown');
});

test('protection modes override only with valid pause state', () => {
  const blocked = {verdict: 'blocked', reason: 'protected_network', ssids: ['ZYQ']};
  const session = '11111111-1111-1111-1111-111111111111';
  assert.equal(applyProtection(blocked, {mode: 'disabled'}, session, time).verdict, 'allow');
  assert.equal(applyProtection(blocked, {mode: 'timed', untilMs: time + 1000}, session, time).reason, 'timed');
  assert.equal(applyProtection(blocked, {mode: 'timed', untilMs: time - 1}, session, time).verdict, 'blocked');
  assert.equal(applyProtection(blocked, {mode: 'session', session}, session, time).reason, 'session');
  assert.equal(applyProtection(blocked, {mode: 'session', session: '22222222-2222-2222-2222-222222222222'}, session, time).verdict, 'blocked');
  assert.equal(applyProtection(blocked, {mode: 'timed', untilMs: time + 3601001}, session, time).verdict, 'blocked');
});

test('local policy can extend but never replace the packaged list', () => {
  const extra = {...good, blockedSSIDs: ['Office']};
  assert.equal(validateSnapshot({...extra, ssids: ['Office']}, policy, time).verdict, 'blocked');
  assert.equal(validateSnapshot({...extra, ssids: ['ZYQ']}, policy, time).verdict, 'blocked');
  assert.deepEqual(validateSnapshot(extra, policy, time).blockedSSIDs, ['ZYQ', 'Office']);
  for (const invalid of ['Home', [''], [42], [null]]) {
    assert.equal(validateSnapshot({...good, blockedSSIDs: invalid}, policy, time).verdict, 'unknown');
  }
});

test('an in-flight allow cannot be the final state after a newer deny', async () => {
  let unblock;
  let started;
  const begin = new Promise(resolve => { started = resolve; });
  const calls = [];
  const published = [];
  const controller = createRuleController({updateSessionRules: async rules => {
    calls.push(rules);
    if (rules.addRules.length) { started(); await new Promise(resolve => { unblock = resolve; }); }
  }}, state => { published.push(state); });
  const allowed = controller.set({verdict: 'allow', ssids: ['Home']});
  await begin;
  const denied = controller.set({verdict: 'blocked', ssids: ['ZYQ']});
  unblock();
  await Promise.all([allowed, denied]);
  assert.equal(calls.length, 2);
  assert.equal(calls[1].addRules.length, 0);
  assert.deepEqual(calls[1].removeRuleIds, [ALLOW_RULE_ID]);
  assert.deepEqual(published.map(state => state.verdict), ['blocked']);
});

test('superseded queued allows are skipped', async () => {
  const calls = [];
  const controller = createRuleController({updateSessionRules: async value => { calls.push(value); }}, () => {});
  const first = controller.set({verdict: 'allow', ssids: ['Home']});
  const second = controller.set({verdict: 'blocked', ssids: ['ZYQ']});
  await Promise.all([first, second]);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].addRules.length, 0);
});

test('failed rule changes are visible and attempt to revoke allow', async () => {
  const calls = [];
  const states = [];
  const controller = createRuleController({updateSessionRules: async value => {
    calls.push(value);
    if (calls.length === 1) throw new Error('simulated DNR failure');
  }}, state => { states.push(state); });
  await controller.set({verdict: 'allow', ssids: ['Home']});
  assert.equal(calls.length, 2);
  assert.equal(calls[1].addRules.length, 0);
  assert.equal(states[0].reason, 'rule_error');
  assert.equal(states[0].rulesApplied, true);
});
