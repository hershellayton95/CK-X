const express = require('express');
const healthController = require('../controllers/healthController');

const router = express.Router();

/**
 * @route GET /api/v1/health
 * @desc Readiness: Redis and Docker must both respond
 * @access Public
 */
router.get('/', healthController.getHealth);

module.exports = router;
