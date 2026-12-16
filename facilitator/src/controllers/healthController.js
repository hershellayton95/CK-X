const healthService = require('../services/healthService');
const logger = require('../utils/logger');

async function getHealth(req, res) {
  try {
    const result = await healthService.getHealth();
    return res.status(result.healthy ? 200 : 503).json({
      status: result.healthy ? 'healthy' : 'degraded',
      checks: result.checks
    });
  } catch (error) {
    logger.error(`Health check failed: ${error.message}`);
    return res.status(503).json({
      status: 'degraded',
      checks: { redis: 'down', docker: 'down' },
      error: error.message
    });
  }
}

module.exports = { getHealth };
