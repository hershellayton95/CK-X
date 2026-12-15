const { test, beforeEach, afterEach, mock } = require('node:test');
const assert = require('node:assert/strict');

const examController = require('../src/controllers/examController');
const redisClient = require('../src/utils/redisClient');
const config = require('../src/config');
const logger = require('../src/utils/logger');

function createRes() {
  return {
    statusCode: null,
    body: null,
    status(code) {
      this.statusCode = code;
      return this;
    },
    json(body) {
      this.body = body;
      return this;
    }
  };
}

async function getPhase(status, multisessionEnabled) {
  const previous = config.multisession.enabled;
  config.multisession.enabled = multisessionEnabled;
  try {
    redisClient.getExamInfo.mock.mockImplementationOnce(async () => ({
      warmUpTimeInSeconds: 180
    }));
    redisClient.getExamStatus.mock.mockImplementationOnce(async () => status);

    const res = createRes();
    await examController.getExamStatus(
      { params: { examId: 'exam-1' } },
      res
    );

    assert.equal(res.statusCode, 200);
    assert.equal(res.body.status, status);
    return res.body;
  } finally {
    config.multisession.enabled = previous;
  }
}

beforeEach(() => {
  for (const method of ['info', 'warn', 'error', 'debug']) {
    mock.method(logger, method, () => {});
  }
  mock.method(redisClient, 'getExamInfo', async () => null);
  mock.method(redisClient, 'getExamStatus', async () => null);
});

afterEach(() => {
  mock.restoreAll();
});

test('getExamStatus returns ready phase for READY', async () => {
  const body = await getPhase('READY', true);
  assert.equal(body.phase, 'ready');
  assert.equal(body.warmUpTimeInSeconds, 180);
});

test('getExamStatus maps multisession CREATED and PROVISIONING to containers', async () => {
  assert.equal((await getPhase('CREATED', true)).phase, 'containers');
  assert.equal((await getPhase('PROVISIONING', true)).phase, 'containers');
});

test('getExamStatus maps PREPARING to cluster', async () => {
  assert.equal((await getPhase('PREPARING', true)).phase, 'cluster');
  assert.equal((await getPhase('PREPARING', false)).phase, 'cluster');
});

test('getExamStatus does not report a containers phase in single-environment mode', async () => {
  assert.equal((await getPhase('CREATED', false)).phase, 'cluster');
  assert.equal((await getPhase('PROVISIONING', false)).phase, 'cluster');
});

test('getExamStatus returns 404 when the exam does not exist', async () => {
  redisClient.getExamInfo.mock.mockImplementationOnce(async () => null);
  const res = createRes();
  await examController.getExamStatus(
    { params: { examId: 'missing' } },
    res
  );
  assert.equal(res.statusCode, 404);
});
