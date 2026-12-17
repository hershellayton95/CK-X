/**
 * Build the canonical status payload shared by the polling endpoint and the
 * SSE stream. `phase` tells the browser which step it is waiting on.
 */
function buildStatusPayload(examId, examInfo, status, { multisessionEnabled } = {}) {
  const phase = status === 'READY'
    ? 'ready'
    : (multisessionEnabled && (status === 'PROVISIONING' || status === 'CREATED'))
      ? 'containers'
      : 'cluster';

  const message = phase === 'ready'
    ? 'Exam environment is ready'
    : phase === 'containers'
      ? 'Starting session containers'
      : 'Creating Kubernetes cluster and running lab setup';

  return {
    id: examId,
    status: status || 'UNKNOWN',
    phase,
    warmUpTimeInSeconds: (examInfo && examInfo.warmUpTimeInSeconds) || 180,
    message
  };
}

module.exports = {
  buildStatusPayload
};
