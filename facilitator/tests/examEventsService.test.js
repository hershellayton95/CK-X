const { test } = require('node:test');
const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const { formatSseEvent, isTerminalStatus, streamExamStatus } = require('../src/services/examEventsService');

test('formatSseEvent emits one data frame', () => {
  assert.equal(formatSseEvent({ status: 'READY' }), 'data: {"status":"READY"}\n\n');
});

test('terminal statuses close the stream', () => {
  for (const s of ['READY', 'PREPARATION_FAILED', 'CLEANUP_FAILED', 'EVALUATION_FAILED']) {
    assert.equal(isTerminalStatus(s), true);
  }
  assert.equal(isTerminalStatus('PREPARING'), false);
});

test('stream clears timers when the client disconnects', async () => {
  const req = new EventEmitter();
  const writes = [];
  const res = {
    setHeader() {},
    flushHeaders() {},
    write(chunk) { writes.push(chunk); },
    end() {}
  };
  const cleared = [];
  let nextId = 1;
  let tick;
  const timers = {
    setInterval(fn) { tick = fn; return nextId++; },
    clearInterval(id) { cleared.push(id); }
  };

  await streamExamStatus(req, res, {
    getExamInfo: async () => ({ warmUpTimeInSeconds: 180 }),
    getExamStatus: async () => 'PREPARING',
    multisessionEnabled: true,
    intervalMs: 10,
    heartbeatMs: 10,
    timers
  });

  assert.ok(writes.some((chunk) => chunk.includes('PREPARING')));
  req.emit('close');
  assert.deepEqual(cleared, [1, 2]);
  assert.equal(typeof tick, 'function');
});

test('terminal status ends the stream without starting timers', async () => {
  const req = new EventEmitter();
  const writes = [];
  let ended = 0;
  let started = 0;
  const res = {
    setHeader() {},
    flushHeaders() {},
    write(chunk) { writes.push(chunk); },
    end() { ended += 1; }
  };

  await streamExamStatus(req, res, {
    getExamInfo: async () => ({ warmUpTimeInSeconds: 60 }),
    getExamStatus: async () => 'READY',
    multisessionEnabled: true,
    timers: {
      setInterval() { started += 1; return started; },
      clearInterval() {}
    }
  });

  assert.ok(writes.some((chunk) => chunk.includes('"status":"READY"')));
  assert.equal(started, 0);
  assert.equal(ended, 1);
});
