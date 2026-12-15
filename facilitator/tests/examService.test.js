const { test, beforeEach, afterEach, mock } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');

const examService = require('../src/services/examService');
const redisClient = require('../src/utils/redisClient');
const logger = require('../src/utils/logger');

beforeEach(() => {
  for (const method of ['info', 'warn', 'error', 'debug']) {
    mock.method(logger, method, () => {});
  }
  mock.method(redisClient, 'getCurrentExamId', async () => null);
  mock.method(redisClient, 'setCurrentExamId', async () => {});
  mock.method(redisClient, 'persistExamInfo', async () => {});
  mock.method(redisClient, 'persistExamStatus', async () => {});
});

afterEach(() => {
  mock.restoreAll();
});

test('createExam reports READY for skipClusterSetup labs', async () => {
  mock.method(fs, 'readFileSync', () =>
    JSON.stringify({ lab: 'kcna-001', skipClusterSetup: true })
  );

  const result = await examService.createExam(
    { id: 'kcna-001', assetPath: 'assets/exams/kcna/001' },
    { multisession: true, sessionId: 'session-1' }
  );

  assert.equal(result.success, true);
  assert.equal(result.data.status, 'READY');
  assert.equal(result.data.message, 'Exam created successfully');

  const statuses = redisClient.persistExamStatus.mock.calls.map(
    (call) => call.arguments[1]
  );
  assert.deepEqual(statuses, ['CREATED', 'READY']);
});

test('createExam keeps CREATED for labs that need a cluster', async () => {
  mock.method(fs, 'readFileSync', () =>
    JSON.stringify({ lab: 'cka-001', workerNodes: 1 })
  );
  const provision = mock.method(
    require('../src/services/environmentService'),
    'provisionForExam',
    async () => ({ success: true })
  );

  try {
    const result = await examService.createExam(
      { id: 'cka-001', assetPath: 'assets/exams/cka/001' },
      { multisession: true, sessionId: 'session-2' }
    );

    assert.equal(result.success, true);
    assert.equal(result.data.status, 'CREATED');
    assert.equal(result.data.message, 'Exam created successfully and environment preparation started');
    assert.equal(provision.mock.callCount(), 1);
  } finally {
    provision.mock.restore();
  }
});
