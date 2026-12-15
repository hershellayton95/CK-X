const { test, beforeEach, afterEach, mock } = require('node:test');
const assert = require('node:assert/strict');

const environmentService = require('../src/services/environmentService');
const sessionService = require('../src/services/sessionService');
const jumphostService = require('../src/services/jumphostService');
const redisClient = require('../src/utils/redisClient');
const providerModule = require('../src/services/environment/provider');
const logger = require('../src/utils/logger');

beforeEach(() => {
  for (const method of ['info', 'warn', 'error', 'debug']) {
    mock.method(logger, method, () => {});
  }
});

afterEach(() => {
  mock.restoreAll();
});

test('provisionForExam records PROVISIONING before containers and PREPARING after', async () => {
  const events = [];
  const session = { id: 'session-1', category: 'cka' };
  const env = {
    provider: 'docker-compose',
    jumphostHost: 'ckx-session-1-jumphost'
  };

  mock.method(sessionService, 'getSession', async () => session);
  mock.method(sessionService, 'updateSession', async (sessionId, patch) => {
    events.push(['session', patch.status]);
    return { ...session, ...patch };
  });
  mock.method(redisClient, 'persistExamStatus', async (examId, status) => {
    events.push(['exam', status]);
    return 'OK';
  });
  mock.method(redisClient, 'getExamStatus', async () => 'READY');
  mock.method(providerModule, 'getProvider', () => ({
    createSession: async () => {
      events.push(['createSession']);
      return env;
    }
  }));
  mock.method(jumphostService, 'setupExamEnvironment', async () => {
    events.push(['prepare']);
    return { success: true };
  });

  const result = await environmentService.provisionForExam('session-1', 'exam-1', 1);

  assert.equal(result.success, true);
  assert.deepEqual(events, [
    ['exam', 'PROVISIONING'],
    ['session', 'PROVISIONING'],
    ['createSession'],
    ['session', 'PREPARING'],
    ['prepare'],
    ['session', 'READY']
  ]);
});

test('provisionForExam marks the exam and session failed when containers fail', async () => {
  const session = { id: 'session-1', category: 'cka' };
  const statusUpdates = [];

  mock.method(sessionService, 'getSession', async () => session);
  mock.method(sessionService, 'updateSession', async (sessionId, patch) => {
    statusUpdates.push(patch.status);
    return { ...session, ...patch };
  });
  mock.method(redisClient, 'persistExamStatus', async () => 'OK');
  mock.method(providerModule, 'getProvider', () => ({
    createSession: async () => {
      throw new Error('compose failed');
    }
  }));

  await assert.rejects(
    environmentService.provisionForExam('session-1', 'exam-1', 1),
    /compose failed/
  );

  assert.deepEqual(statusUpdates, ['PROVISIONING', 'PREPARATION_FAILED']);
});
