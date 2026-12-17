const childProcess = require('node:child_process');
const redisClient = require('../utils/redisClient');
const logger = require('../utils/logger');

const DOCKER_TIMEOUT_MS = 3000;
const REDIS_TIMEOUT_MS = 2000;

function checkRedis(timeoutMs = REDIS_TIMEOUT_MS) {
  // node-redis keeps reconnecting forever, so a bare ping() can stay pending
  // long past any probe deadline. Race it so readiness fails fast.
  return new Promise((resolve) => {
    let settled = false;
    let timer;
    const finish = (value) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(value);
    };
    timer = setTimeout(() => {
      logger.debug('Redis health check timed out');
      finish('down');
    }, timeoutMs);
    if (typeof timer.unref === 'function') timer.unref();

    try {
      redisClient.ping()
        .then(() => finish('ok'))
        .catch((error) => {
          logger.debug(`Redis health check failed: ${error.message}`);
          finish('down');
        });
    } catch (error) {
      logger.debug(`Redis health check failed: ${error.message}`);
      finish('down');
    }
  });
}

function checkDocker() {
  return new Promise((resolve) => {
    childProcess.execFile(
      'docker',
      ['version', '--format', '{{.Server.Version}}'],
      { timeout: DOCKER_TIMEOUT_MS },
      (error) => {
        if (error) logger.debug(`Docker health check failed: ${error.message}`);
        resolve(error ? 'down' : 'ok');
      }
    );
  });
}

async function getHealth() {
  const [redis, docker] = await Promise.all([checkRedis(), checkDocker()]);
  return {
    healthy: redis === 'ok' && docker === 'ok',
    checks: { redis, docker }
  };
}

module.exports = {
  getHealth,
  checkRedis,
  checkDocker
};
