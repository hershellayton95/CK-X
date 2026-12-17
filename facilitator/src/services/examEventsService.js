const { buildStatusPayload } = require('./examStatusService');

const TERMINAL_STATUSES = new Set([
  'READY',
  'COMPLETED',
  'CLEANING_UP',
  'PREPARATION_FAILED',
  'CLEANUP_FAILED',
  'EVALUATION_FAILED'
]);

function isTerminalStatus(status) {
  return TERMINAL_STATUSES.has(status);
}

function formatSseEvent(payload) {
  return `data: ${JSON.stringify(payload)}\n\n`;
}

/**
 * Stream exam status as server-sent events.
 *
 * Sends the current payload immediately, polls every `intervalMs`, emits only
 * when the payload changes, and writes a heartbeat comment every
 * `heartbeatMs`. Timers are cleared when the client disconnects or the exam
 * reaches a terminal status.
 */
async function streamExamStatus(req, res, {
  getExamInfo,
  getExamStatus,
  multisessionEnabled,
  intervalMs = 1000,
  heartbeatMs = 15000,
  timers = { setInterval, clearInterval }
} = {}) {
  res.setHeader('Content-Type', 'text/event-stream');
  res.setHeader('Cache-Control', 'no-cache');
  res.setHeader('Connection', 'keep-alive');
  if (typeof res.flushHeaders === 'function') res.flushHeaders();

  let stopped = false;
  let pollTimer;
  let heartbeatTimer;
  let lastSerialized = null;

  const stop = () => {
    if (stopped) return;
    stopped = true;
    timers.clearInterval(pollTimer);
    timers.clearInterval(heartbeatTimer);
    try {
      res.end();
    } catch (error) {
      // The client may already be gone.
    }
  };

  req.on('close', stop);

  const send = async () => {
    if (stopped) return;
    try {
      const [examInfo, status] = await Promise.all([getExamInfo(), getExamStatus()]);
      if (stopped) return;

      const payload = buildStatusPayload(
        req.params && req.params.examId,
        examInfo,
        status,
        { multisessionEnabled }
      );
      const serialized = JSON.stringify(payload);
      if (serialized !== lastSerialized) {
        lastSerialized = serialized;
        res.write(formatSseEvent(payload));
      }

      if (isTerminalStatus(status)) stop();
    } catch (error) {
      if (stopped) return;
      // Keep the stream alive for transient read failures; the client falls
      // back to polling if the connection itself fails. Use a custom event
      // name so EventSource.onerror is not triggered for a healthy stream.
      res.write(`event: stream-error\ndata: ${JSON.stringify({ message: error.message })}\n\n`);
    }
  };

  await send();

  if (!stopped) {
    pollTimer = timers.setInterval(send, intervalMs);
    heartbeatTimer = timers.setInterval(() => {
      if (!stopped) res.write(': heartbeat\n\n');
    }, heartbeatMs);
  }
}

module.exports = {
  formatSseEvent,
  isTerminalStatus,
  streamExamStatus
};
