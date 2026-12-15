const childProcess = require('node:child_process');
const redisClient = require('../utils/redisClient');
const logger = require('../utils/logger');

const DOCKER_TIMEOUT_MS = 3000;

function checkRedis() {
  return redisClient.ping()
    .then(() => 'ok')
    .catch((error) => {
      logger.debug(`Redis health check failed: ${error.message}`);
      return 'down';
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
