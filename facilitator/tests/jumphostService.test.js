const { test, beforeEach, afterEach, mock } = require('node:test');
const assert = require('node:assert/strict');

const jumphostService = require('../src/services/jumphostService');
const sshService = require('../src/services/sshService');
const redisClient = require('../src/utils/redisClient');
const remoteDesktopService = require('../src/services/remoteDesktopService');
const logger = require('../src/utils/logger');

function silenceLogger() {
  for (const method of ['info', 'warn', 'error', 'debug']) {
    mock.method(logger, method, () => {});
  }
}

beforeEach(() => {
  silenceLogger();
  mock.method(sshService, 'executeCommand', async () => ({
    exitCode: 0,
    stdout: '',
    stderr: ''
  }));
  mock.method(redisClient, 'persistExamStatus', async () => 'OK');
  mock.method(remoteDesktopService, 'restartVncSession', async () => {});
});

afterEach(() => {
  mock.restoreAll();
});

test('setupExamEnvironment prepares the environment and marks the exam READY', async () => {
  sshService.executeCommand.mock.mockImplementationOnce(async () => ({
    exitCode: 0,
    stdout: 'Environment prepared successfully',
    stderr: ''
  }));

  const result = await jumphostService.setupExamEnvironment('test-exam-id', 2);

  assert.deepEqual(
    redisClient.persistExamStatus.mock.calls.map(call => call.arguments),
    [
      ['test-exam-id', 'PREPARING'],
      ['test-exam-id', 'READY']
    ]
  );
  assert.equal(remoteDesktopService.restartVncSession.mock.callCount(), 1);
  assert.deepEqual(
    sshService.executeCommand.mock.calls[0].arguments,
    ['prepare-exam-env 2 test-exam-id', {}]
  );
  assert.deepEqual(result, {
    success: true,
    message: 'Exam environment prepared successfully',
    details: { stdout: 'Environment prepared successfully' }
  });
});

test('setupExamEnvironment marks PREPARATION_FAILED when the jumphost command fails', async () => {
  sshService.executeCommand.mock.mockImplementationOnce(async () => ({
    exitCode: 1,
    stdout: '',
    stderr: 'Failed to prepare environment'
  }));

  const result = await jumphostService.setupExamEnvironment('test-exam-id');

  assert.deepEqual(
    redisClient.persistExamStatus.mock.calls.map(call => call.arguments),
    [
      ['test-exam-id', 'PREPARING'],
      ['test-exam-id', 'PREPARATION_FAILED']
    ]
  );
  assert.deepEqual(result, {
    success: false,
    error: 'Failed to prepare exam environment',
    details: {
      stdout: '',
      stderr: 'Failed to prepare environment',
      exitCode: 1
    }
  });
});

test('setupExamEnvironment marks PREPARATION_FAILED on unexpected errors', async () => {
  sshService.executeCommand.mock.mockImplementationOnce(async () => {
    throw new Error('Unexpected error');
  });

  const result = await jumphostService.setupExamEnvironment('test-exam-id');

  assert.deepEqual(
    redisClient.persistExamStatus.mock.calls.map(call => call.arguments),
    [
      ['test-exam-id', 'PREPARING'],
      ['test-exam-id', 'PREPARATION_FAILED']
    ]
  );
  assert.deepEqual(result, {
    success: false,
    error: 'Error preparing exam environment',
    message: 'Unexpected error'
  });
});

test('setupExamEnvironment targets per-session jumphost without restarting shared VNC', async () => {
  const env = { jumphostHost: 'ckx-session-jumphost' };
  sshService.executeCommand.mock.mockImplementationOnce(async () => ({
    exitCode: 0,
    stdout: 'ok',
    stderr: ''
  }));

  const result = await jumphostService.setupExamEnvironment('exam-1', 1, { env });

  assert.equal(result.success, true);
  assert.equal(remoteDesktopService.restartVncSession.mock.callCount(), 0);
  assert.deepEqual(
    sshService.executeCommand.mock.calls[0].arguments,
    ['prepare-exam-env 1 exam-1', { host: 'ckx-session-jumphost' }]
  );
});

test('cleanupExamEnvironment runs cleanup and marks the exam COMPLETED', async () => {
  sshService.executeCommand.mock.mockImplementationOnce(async () => ({
    exitCode: 0,
    stdout: 'Environment cleaned up successfully',
    stderr: ''
  }));

  const result = await jumphostService.cleanupExamEnvironment('test-exam-id');

  assert.deepEqual(
    redisClient.persistExamStatus.mock.calls.map(call => call.arguments),
    [
      ['test-exam-id', 'CLEANING_UP'],
      ['test-exam-id', 'COMPLETED']
    ]
  );
  assert.deepEqual(sshService.executeCommand.mock.calls[0].arguments, [
    'cleanup-exam-env',
    {}
  ]);
  assert.deepEqual(result, {
    success: true,
    message: 'Exam environment cleaned up successfully',
    details: { stdout: 'Environment cleaned up successfully' }
  });
});

test('cleanupExamEnvironment marks CLEANUP_FAILED when the jumphost command fails', async () => {
  sshService.executeCommand.mock.mockImplementationOnce(async () => ({
    exitCode: 1,
    stdout: '',
    stderr: 'Failed to clean up environment'
  }));

  const result = await jumphostService.cleanupExamEnvironment('test-exam-id');

  assert.deepEqual(
    redisClient.persistExamStatus.mock.calls.map(call => call.arguments),
    [
      ['test-exam-id', 'CLEANING_UP'],
      ['test-exam-id', 'CLEANUP_FAILED']
    ]
  );
  assert.deepEqual(result, {
    success: false,
    error: 'Failed to clean up exam environment',
    details: {
      stdout: '',
      stderr: 'Failed to clean up environment',
      exitCode: 1
    }
  });
});
