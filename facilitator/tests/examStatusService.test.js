const { test } = require('node:test');
const assert = require('node:assert/strict');
const { buildStatusPayload } = require('../src/services/examStatusService');

test('READY is phase ready', () => {
  const p = buildStatusPayload('e1', { warmUpTimeInSeconds: 180 }, 'READY', { multisessionEnabled: true });
  assert.equal(p.phase, 'ready');
  assert.equal(p.warmUpTimeInSeconds, 180);
});

test('CREATED and PROVISIONING are containers in multisession', () => {
  assert.equal(buildStatusPayload('e1', {}, 'CREATED', { multisessionEnabled: true }).phase, 'containers');
  assert.equal(buildStatusPayload('e1', {}, 'PROVISIONING', { multisessionEnabled: true }).phase, 'containers');
});

test('PREPARING is cluster', () => {
  assert.equal(buildStatusPayload('e1', {}, 'PREPARING', { multisessionEnabled: true }).phase, 'cluster');
});

test('single-environment CREATED is cluster', () => {
  assert.equal(buildStatusPayload('e1', {}, 'CREATED', { multisessionEnabled: false }).phase, 'cluster');
});

test('missing status becomes UNKNOWN and the default warm-up hint is 180', () => {
  const p = buildStatusPayload('e1', {}, undefined, { multisessionEnabled: true });
  assert.equal(p.status, 'UNKNOWN');
  assert.equal(p.warmUpTimeInSeconds, 180);
});
