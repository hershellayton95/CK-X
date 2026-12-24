const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const { ROOT, createBundleFixture, writeChecksums } = require('./helpers/offlineBundleFixture');
const bundleScript = path.join(ROOT, 'scripts/offline-bundle.sh');

function verify(bundle) {
  return spawnSync('bash', [bundleScript, 'verify', '--bundle', bundle], { encoding: 'utf8' });
}

test('offline-bundle verify accepts a complete fixture and rejects tampering or missing files', () => {
  const bundle = createBundleFixture();
  try {
    const ok = verify(bundle);
    assert.equal(ok.status, 0, ok.stderr);
    assert.match(ok.stdout, /Bundle verified/);

    fs.appendFileSync(path.join(bundle, 'manifest.json'), 'tampered\n');
    const tampered = verify(bundle);
    assert.notEqual(tampered.status, 0);
    assert.match(tampered.stderr, /checksum verification failed/i);

    writeChecksums(bundle);
    assert.equal(verify(bundle).status, 0);

    fs.rmSync(path.join(bundle, 'helm/charts/nginx-25.2.22.tgz'));
    const missing = verify(bundle);
    assert.notEqual(missing.status, 0);
    assert.match(missing.stderr, /missing required path/i);

    fs.writeFileSync(path.join(bundle, 'helm/charts/nginx-25.2.22.tgz'), 'fixture helm/charts/nginx-25.2.22.tgz\n');
    writeChecksums(bundle);
    fs.rmSync(path.join(bundle, 'docs-site/docs/home/index.html'));
    const missingDocs = verify(bundle);
    assert.notEqual(missingDocs.status, 0);
    assert.match(missingDocs.stderr, /missing required path.*docs-site\/docs\/home\/index\.html/i);
  } finally {
    fs.rmSync(bundle, { recursive: true, force: true });
  }
});

test('offline-bundle verify requires executable wrappers', () => {
  const bundle = createBundleFixture();
  try {
    fs.chmodSync(path.join(bundle, 'bin/helm'), 0o644);
    writeChecksums(bundle);
    const result = verify(bundle);
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /not executable/i);
  } finally {
    fs.rmSync(bundle, { recursive: true, force: true });
  }
});

test('offline-bundle import --all loads every image set', () => {
  const bundle = createBundleFixture();
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ckx-offline-import-'));
  try {
    const log = path.join(dir, 'docker.log');
    const bin = path.join(dir, 'bin');
    fs.mkdirSync(bin);
    const fakeDocker = path.join(bin, 'docker');
    fs.writeFileSync(fakeDocker, [
      '#!/bin/bash',
      'if [ "$1" = "info" ]; then exit 0; fi',
      'if [ "$1" = "load" ]; then printf "%s\\n" "$*" >> "$DOCKER_LOG"; exit 0; fi',
      'exit 0',
      ''
    ].join('\n'));
    fs.chmodSync(fakeDocker, 0o755);
    const env = { ...process.env, PATH: `${bin}:${process.env.PATH}`, DOCKER_LOG: log };

    const all = spawnSync('bash', [bundleScript, 'import', '--bundle', bundle, '--all'], { encoding: 'utf8', env });
    assert.equal(all.status, 0, all.stderr);
    const loaded = fs.readFileSync(log, 'utf8');
    for (const set of ['host', 'cluster', 'jumphost', 'workloads']) {
      assert.match(loaded, new RegExp(`load -i .*/images/${set}-images\\.tar`));
    }

    fs.writeFileSync(log, '');
    const host = spawnSync('bash', [bundleScript, 'import', '--bundle', bundle], { encoding: 'utf8', env });
    assert.equal(host.status, 0, host.stderr);
    const defaultLoaded = fs.readFileSync(log, 'utf8').trim().split('\n');
    assert.equal(defaultLoaded.length, 1);
    assert.match(defaultLoaded[0], /images\/host-images\.tar$/);
  } finally {
    fs.rmSync(bundle, { recursive: true, force: true });
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('offline-bundle help documents export/import/verify', () => {
  const result = spawnSync('bash', [bundleScript, '--help'], { encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /export --output/);
  assert.match(result.stdout, /import --bundle/);
  assert.match(result.stdout, /verify --bundle/);
  assert.match(result.stdout, /--skip-pull/);
  assert.match(result.stdout, /--charts-dir/);
  assert.match(result.stdout, /--docs-dir/);
});

test('offline shell scripts and wrappers pass bash syntax checks', () => {
  const files = [
    'scripts/offline-bundle.sh',
    'scripts/install.sh',
    'scripts/preflight.sh',
    'compose-deploy.sh',
    'scripts/offline/helm',
    'scripts/offline/docker',
    'jumphost/scripts/start-jumphost.sh',
    'jumphost/scripts/prepare-exam-env.sh',
    'jumphost/scripts/cleanup-exam-env.sh',
    'kind-cluster/entrypoint.sh',
    'kind-cluster/scripts/env-setup',
    'kind-cluster/scripts/env-cleanup',
    'facilitator/assets/exams/cka/002/scripts/setup/q4_setup.sh',
    'facilitator/assets/exams/cka/002/scripts/setup/q13_setup.sh',
    'facilitator/assets/exams/cka/008/scripts/setup/q7_setup.sh',
    'facilitator/assets/exams/cka/008/scripts/setup/q13_setup.sh',
    'facilitator/assets/exams/other/001/scripts/setup/q10_setup.sh',
    'facilitator/assets/exams/other/001/scripts/setup/q11_setup.sh',
    'facilitator/assets/exams/other/001/scripts/setup/q12_setup.sh',
    'facilitator/assets/exams/other/001/scripts/setup/q15_setup.sh'
  ];
  for (const rel of files) {
    const result = spawnSync('bash', ['-n', path.join(ROOT, rel)], { encoding: 'utf8' });
    assert.equal(result.status, 0, `${rel}: ${result.stderr}`);
  }
});

test('offline runtime wiring uses bundle registry, charts, and manifests', () => {
  const jumphost = fs.readFileSync(path.join(ROOT, 'jumphost/scripts/start-jumphost.sh'), 'utf8');
  assert.match(jumphost, /registry-mirrors/);
  assert.match(jumphost, /insecure-registries/);
  assert.match(jumphost, /\/etc\/ckx-offline-env/);
  assert.match(jumphost, /docker-compose-linux-x86_64/);
  assert.match(jumphost, /bin\/docker/);
  assert.match(jumphost, /\/usr\/local\/bin\/docker\.real/);

  const envSetup = fs.readFileSync(path.join(ROOT, 'kind-cluster/scripts/env-setup'), 'utf8');
  assert.match(envSetup, /registries:\n  config: \|/);
  for (const registry of ['docker.io', 'quay.io', 'ghcr.io', 'gcr.io', 'k8s.gcr.io', 'registry.k8s.io']) {
    assert.ok(envSetup.includes(registry), `missing mirror for ${registry}`);
  }
  assert.ok(envSetup.includes('quay.io/\\$1'));

  const entrypoint = fs.readFileSync(path.join(ROOT, 'kind-cluster/entrypoint.sh'), 'utf8');
  assert.match(entrypoint, /CKX_OFFLINE_DIR/);
  assert.match(entrypoint, /cluster-images\.tar|cluster/);
  assert.match(entrypoint, /ckx-offline-env/);

  const provider = fs.readFileSync(path.join(ROOT, 'facilitator/src/services/environment/dockerComposeProvider.js'), 'utf8');
  assert.match(provider, /COMPOSE_OFFLINE_FILE_CANDIDATES/);
  assert.match(provider, /CKX_OFFLINE_HOST_DIR must be set/);
  assert.match(provider, /'--no-build', '--pull', 'never'/);
  assert.match(provider, /baseComposeEnv\(\{ sessionId, vncPassword \}\)/);

  const install = fs.readFileSync(path.join(ROOT, 'scripts/install.sh'), 'utf8');
  assert.match(install, /--offline/);
  assert.match(install, /--bundle/);
  assert.match(install, /manifest_field ckxVersion/);
  assert.match(install, /COMPOSE_FILE=docker-compose\.yml:docker-compose\.offline\.yml/);
  assert.match(install, /--no-build --pull never/);

  const deploy = fs.readFileSync(path.join(ROOT, 'compose-deploy.sh'), 'utf8');
  assert.match(deploy, /--offline/);
  assert.match(deploy, /--bundle/);
  assert.match(deploy, /--no-build --pull never/);

  const preflight = fs.readFileSync(path.join(ROOT, 'scripts/preflight.sh'), 'utf8');
  assert.match(preflight, /CKX_OFFLINE_HOST_DIR/);
  assert.match(preflight, /offline bundle/);

  const bundleScript = fs.readFileSync(path.join(ROOT, 'scripts/offline-bundle.sh'), 'utf8');
  assert.match(bundleScript, /manifests\/\*\.yaml/);
  assert.match(bundleScript, /fluentd:latest/);
  assert.match(bundleScript, /prepare_docs_site/);
  assert.match(bundleScript, /docs\/home\/index\.html/);
  assert.match(bundleScript, /mirror-kubernetes-docs\.py/);

  const mirrorScript = fs.readFileSync(path.join(ROOT, 'scripts/offline/mirror-kubernetes-docs.py'), 'utf8');
  assert.match(mirrorScript, /jquery-3\.7\.1\.min\.js/);
  assert.match(mirrorScript, /JQUERY_SHA512/);
  assert.match(mirrorScript, /katex@0\.16\.10/);
  assert.match(mirrorScript, /mermaid@9\.3\.0/);
  assert.match(mirrorScript, /iframe-resizer\/4\.3\.9/);
  assert.match(mirrorScript, /googletagmanager/);
  assert.match(mirrorScript, /sitemap\.xml/);

  const ps = fs.readFileSync(path.join(ROOT, 'scripts/install.ps1'), 'utf8');
  assert.match(ps, /offline/i);
  assert.match(ps, /install\.sh --offline --bundle/);
});
