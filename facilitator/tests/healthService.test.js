const { test, beforeEach, afterEach, mock } = require('node:test');
const assert = require('node:assert/strict');
const childProcess = require('node:child_process');
const redisClient = require('../src/utils/redisClient');
const logger = require('../src/utils/logger');
const healthService = require('../src/services/healthService');

beforeEach(() => {
  for (const method of ['info', 'warn', 'error', 'debug']) {
    mock.method(logger, method, () => {});
  }
});

afterEach(() => mock.restoreAll());

function dockerOk() {
  mock.method(childProcess, 'execFile', (cmd, args, opts, cb) => cb(null, '29.0.0\n', ''));
}

function dockerDown() {
  mock.method(childProcess, 'execFile', (cmd, args, opts, cb) => cb(new Error('daemon down')));
}

test('getHealth is healthy when Redis and Docker respond', async () => {
  mock.method(redisClient, 'ping', async () => 'PONG');
  dockerOk();
  const result = await healthService.getHealth();
  assert.equal(result.healthy, true);
  assert.deepEqual(result.checks, { redis: 'ok', docker: 'ok' });
});

test('getHealth is degraded when Redis is down', async () => {
  mock.method(redisClient, 'ping', async () => { throw new Error('redis down'); });
  dockerOk();
  const result = await healthService.getHealth();
  assert.equal(result.healthy, false);
  assert.deepEqual(result.checks, { redis: 'down', docker: 'ok' });
});

test('getHealth is degraded when Docker is down', async () => {
  mock.method(redisClient, 'ping', async () => 'PONG');
  dockerDown();
  const result = await healthService.getHealth();
  assert.equal(result.healthy, false);
  assert.deepEqual(result.checks, { redis: 'ok', docker: 'down' });
});

test('checkRedis times out when ping never settles', async () => {
  mock.method(redisClient, 'ping', () => new Promise(() => {}));
  const result = await healthService.checkRedis(10);
  assert.equal(result, 'down');
});
