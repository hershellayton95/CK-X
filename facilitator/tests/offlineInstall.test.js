const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const { ROOT, createBundleFixture } = require('./helpers/offlineBundleFixture');
const installScript = path.join(ROOT, 'scripts/install.sh');

test('install.sh --offline uses the bundle, writes offline env, and never builds or pulls', () => {
  const bundle = createBundleFixture();
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'ckx-offline-install-'));
  const fakeBin = path.join(work, 'bin');
  const cwd = path.join(work, 'project');
  fs.mkdirSync(fakeBin, { recursive: true });
  fs.mkdirSync(cwd, { recursive: true });
  const dockerLog = path.join(work, 'docker.log');

  const fakeDocker = `#!/bin/sh
printf '%s\\n' "$*" >> ${JSON.stringify(dockerLog)}
case "$1" in
  info) exit 0 ;;
  load) exit 0 ;;
  compose)
    case "$*" in
      *" version"*) exit 0 ;;
      *" ps webapp"*|*" ps facilitator"*) echo healthy; exit 0 ;;
      *) exit 0 ;;
    esac
    ;;
esac
exit 0
`;
  for (const [name, body] of [
    ['docker', fakeDocker],
    ['ss', '#!/bin/sh\nexit 0\n'],
    ['lsof', '#!/bin/sh\nexit 1\n'],
    ['sleep', '#!/bin/sh\nexit 0\n'],
    ['xdg-open', '#!/bin/sh\nexit 0\n'],
    ['open', '#!/bin/sh\nexit 0\n'],
    ['python3', '#!/bin/sh\nexit 1\n'],
    ['python', '#!/bin/sh\nexit 1\n']
  ]) {
    const file = path.join(fakeBin, name);
    fs.writeFileSync(file, body);
    fs.chmodSync(file, 0o755);
  }

  try {
    const result = spawnSync('bash', [installScript, '--offline', '--bundle', bundle], {
      cwd,
      encoding: 'utf8',
      timeout: 30000,
      env: {
        ...process.env,
        PATH: `${fakeBin}:${process.env.PATH}`,
        HTTP_PROXY: 'http://stale-proxy.invalid:3128',
        HTTPS_PROXY: 'http://stale-proxy.invalid:3128',
        CKX_VERSION: '',
        CKX_OFFLINE: '',
        CKX_OFFLINE_BUNDLE: ''
      }
    });
    assert.equal(result.status, 0, `stdout:\n${result.stdout}\nstderr:\n${result.stderr}`);

    const projectDir = path.join(cwd, 'ck-x-simulator');
    const env = fs.readFileSync(path.join(projectDir, '.env'), 'utf8');
    assert.match(env, /^CKX_REGISTRY=ghcr\.io\/hershellayton95$/m);
    assert.match(env, /^SESSION_IMAGE_TAG=1\.1\.11-test$/m);
    assert.match(env, /^CKX_OFFLINE=true$/m);
    assert.match(env, new RegExp(`^CKX_OFFLINE_HOST_DIR=${bundle.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`, 'm'));
    assert.match(env, /^CKX_OFFLINE_REGISTRY=offline-registry:5000$/m);
    assert.match(env, /^COMPOSE_FILE=docker-compose\.yml:docker-compose\.offline\.yml$/m);
    assert.doesNotMatch(env, /^(?:HTTP_PROXY|HTTPS_PROXY|CKX_NO_PROXY)=/m);
    assert.ok(fs.existsSync(path.join(projectDir, 'docker-compose.yml')));
    assert.ok(fs.existsSync(path.join(projectDir, 'docker-compose.offline.yml')));

    const log = fs.readFileSync(dockerLog, 'utf8').trim().split('\n');
    assert.ok(log.some(line => line.startsWith('load -i ') && line.endsWith('/images/host-images.tar')));
    const up = log.find(line => line.startsWith('compose ') && line.includes(' up '));
    assert.ok(up, 'docker compose up was not called');
    assert.match(up, /--no-build/);
    assert.match(up, /--pull never/);
    assert.doesNotMatch(log.join('\n'), /(?:^| )build(?: |$)/);
    assert.doesNotMatch(log.join('\n'), / pull /);
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
    fs.rmSync(bundle, { recursive: true, force: true });
  }
});

test('install.sh --offline rejects a missing or mismatched bundle version', () => {
  const bundle = createBundleFixture();
  try {
    const missing = spawnSync('bash', [installScript, '--offline'], { encoding: 'utf8' });
    assert.notEqual(missing.status, 0);
    assert.match(missing.stderr, /--offline requires --bundle/);

    const mismatch = spawnSync('bash', [installScript, '--offline', '--bundle', bundle, '--version', '9.9.9'], { encoding: 'utf8' });
    assert.notEqual(mismatch.status, 0);
    assert.match(mismatch.stderr, /contains CK-X version 1\.1\.11-test, not 9\.9\.9/);
  } finally {
    fs.rmSync(bundle, { recursive: true, force: true });
  }
});

test('offline lab setup scripts route manifests, charts, and images to the bundle', () => {
  const checks = [
    ['facilitator/assets/exams/cka/002/scripts/setup/q4_setup.sh', /metrics-server-components\.yaml/],
    ['facilitator/assets/exams/cka/002/scripts/setup/q13_setup.sh', /gateway-api-v0\.8\.0-standard-install\.yaml/],
    ['facilitator/assets/exams/cka/008/scripts/setup/q7_setup.sh', /metrics-server-components\.yaml/],
    ['facilitator/assets/exams/cka/008/scripts/setup/q13_setup.sh', /gateway-api-v1\.2\.1-standard-install\.yaml/],
    ['facilitator/assets/exams/cka/008/scripts/setup/q13_setup.sh', /nginx-gateway-fabric-1\.6\.0\.tgz/],
    ['facilitator/assets/exams/other/001/scripts/setup/q10_setup.sh', /docker tag progrium\/stress:latest stress:latest/],
    ['facilitator/assets/exams/other/001/scripts/setup/q10_setup.sh', /docker tag polinux\/stress:latest stress:latest/],
    ['facilitator/assets/exams/other/001/scripts/setup/q11_setup.sh', /bin\/docker-compose-linux-x86_64/],
    ['facilitator/assets/exams/other/001/scripts/setup/q12_setup.sh', /sed -i .*RUN npm install/],
    ['facilitator/assets/exams/other/001/scripts/setup/q15_setup.sh', /sed -i .*RUN npm install/]
  ];
  for (const [rel, pattern] of checks) {
    const body = fs.readFileSync(path.join(ROOT, rel), 'utf8');
    assert.match(body, pattern, `${rel} should use the offline bundle`);
    assert.match(body, /CKX_OFFLINE/, `${rel} should keep online behavior when offline mode is off`);
  }
});
