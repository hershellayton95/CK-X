const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '../..');

function read(rel) {
  return fs.readFileSync(path.join(ROOT, rel), 'utf8');
}

function serviceBlock(compose, name) {
  const marker = `\n  ${name}:`;
  const start = compose.indexOf(marker);
  if (start === -1) return undefined;
  const rest = compose.slice(start + marker.length);
  const next = rest.search(/\n  [a-z0-9-]+:/);
  return next === -1 ? rest : rest.slice(0, next);
}

test('root compose shares the static pod manifest directory between jumphost and cluster host', () => {
  const compose = read('docker-compose.yaml');
  for (const service of ['jumphost', 'k8s-api-server']) {
    const block = serviceBlock(compose, service);
    assert.ok(block, `missing ${service}`);
    assert.match(block, /static-manifests:\/etc\/kubernetes\/manifests/, `${service} must mount shared static manifests`);
  }
  assert.match(compose, /\nvolumes:\n(?:.*\n)*  static-manifests:/);
});

test('session compose shares a per-session static pod manifest volume', () => {
  const compose = read('facilitator/docker-compose.session.yaml');
  for (const service of ['k8s-api-server', 'jumphost']) {
    const block = serviceBlock(compose, service);
    assert.ok(block, `missing ${service}`);
    assert.match(block, /static-manifests:\/etc\/kubernetes\/manifests/, `${service} must mount shared static manifests`);
  }
  assert.match(compose, /static-manifests:\n    name: ckx-\$\{SESSION_ID\}-static-manifests/);
});

test('k3d server node consumes shared manifests as static pods', () => {
  const script = read('kind-cluster/scripts/env-setup');
  assert.match(script, /mkdir -p \/etc\/kubernetes\/manifests/);
  assert.match(script, /- volume: \/etc\/kubernetes\/manifests:\/var\/lib\/rancher\/k3s\/agent\/pod-manifests/);
  assert.match(script, /nodeFilters:\n      - server:0/);
});

test('exam cleanup removes static pod manifests', () => {
  const script = read('jumphost/scripts/cleanup-exam-env.sh');
  assert.match(script, /find \/etc\/kubernetes\/manifests .* -delete/);
});

test('all static pod exercises have setup and validation scripts', () => {
  const files = [
    'facilitator/assets/exams/cka/001/scripts/setup/q2_setup.sh',
    'facilitator/assets/exams/cka/001/scripts/validation/q2_s1_validate_static_pod.sh',
    'facilitator/assets/exams/cka/001/scripts/validation/q2_s2_validate_static_pod_config.sh',
    'facilitator/assets/exams/cka/004/scripts/setup/q7_setup.sh',
    'facilitator/assets/exams/cka/004/scripts/validation/q7_s1_validate_file.sh',
    'facilitator/assets/exams/cka/004/scripts/validation/q7_s2_validate_content.sh'
  ];
  for (const file of files) {
    assert.ok(fs.existsSync(path.join(ROOT, file)), `${file} missing`);
  }
});
