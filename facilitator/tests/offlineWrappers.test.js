const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const { ROOT } = require('./helpers/offlineBundleFixture');
const helmWrapper = path.join(ROOT, 'scripts/offline/helm');
const dockerWrapper = path.join(ROOT, 'scripts/offline/docker');

function run(command, args, options = {}) {
  return spawnSync(command, args, { encoding: 'utf8', ...options });
}

test('offline Helm wrapper serves bundled repo indexes, charts, and delegates the rest', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ckx-offline-helm-'));
  try {
    const home = path.join(dir, 'home');
    const bundle = path.join(dir, 'bundle');
    const charts = path.join(bundle, 'helm/charts');
    fs.mkdirSync(charts, { recursive: true });
    fs.mkdirSync(home, { recursive: true });
    fs.writeFileSync(path.join(bundle, 'helm/index.yaml'), 'apiVersion: v1\nentries:\n  nginx: []\n');
    fs.writeFileSync(path.join(bundle, 'helm/jetstack-index.yaml'), 'apiVersion: v1\nentries:\n  cert-manager: []\n');
    const chartSource = path.join(dir, 'chart-source');
    fs.mkdirSync(chartSource, { recursive: true });
    fs.writeFileSync(path.join(chartSource, 'Chart.yaml'), 'name: cert-manager\n');
    const tarResult = run('tar', ['-czf', path.join(charts, 'cert-manager-v1.22.0.tgz'), '-C', chartSource, '.']);
    assert.equal(tarResult.status, 0, tarResult.stderr);
    for (const name of ['nginx-25.2.22.tgz', 'redis-28.3.20.tgz', 'nginx-gateway-fabric-1.6.0.tgz']) {
      fs.writeFileSync(path.join(charts, name), `chart ${name}\n`);
    }
    const log = path.join(dir, 'helm-real.log');
    const helmReal = path.join(dir, 'helm.real');
    fs.writeFileSync(helmReal, `#!/bin/bash\nprintf '%s\\n' "$*" >> ${JSON.stringify(log)}\nexit 0\n`);
    fs.chmodSync(helmReal, 0o755);

    const localRepo = path.join(dir, 'local-repo');
    fs.mkdirSync(localRepo, { recursive: true });
    fs.writeFileSync(path.join(localRepo, 'index.yaml'), 'apiVersion: v1\nentries:\n  custom: []\n');
    fs.writeFileSync(path.join(localRepo, 'custom-1.0.0.tgz'), 'custom chart\n');

    const env = {
      ...process.env,
      HELM_REAL: helmReal,
      CKX_OFFLINE_DIR: bundle,
      HOME: home,
      XDG_CONFIG_HOME: '',
      XDG_CACHE_HOME: '',
      HELM_CONFIG_HOME: '',
      HELM_CACHE_HOME: '',
      HELM_REPOSITORY_CONFIG: '',
      HELM_REPOSITORY_CACHE: ''
    };

    const add = run('bash', [helmWrapper, 'repo', 'add', 'bitnami', 'https://charts.bitnami.com/bitnami'], { env });
    assert.equal(add.status, 0, add.stderr);
    const configDir = path.join(home, '.config/helm');
    const cacheDir = path.join(home, '.cache/helm/repository');
    assert.match(fs.readFileSync(path.join(configDir, 'repositories.yaml'), 'utf8'), /name: "bitnami"/);
    assert.match(fs.readFileSync(path.join(configDir, 'repositories.yaml'), 'utf8'), /url: "https:\/\/charts\.bitnami\.com\/bitnami"/);
    assert.equal(fs.readFileSync(path.join(cacheDir, 'bitnami-index.yaml'), 'utf8'), 'apiVersion: v1\nentries:\n  nginx: []\n');

    const addJetstack = run('bash', [helmWrapper, 'repo', 'add', 'jetstack', 'https://charts.jetstack.io'], { env });
    assert.equal(addJetstack.status, 0, addJetstack.stderr);
    const addLocal = run('bash', [helmWrapper, 'repo', 'add', 'local', localRepo], { env });
    assert.equal(addLocal.status, 0, addLocal.stderr);
    assert.equal(fs.readFileSync(path.join(cacheDir, 'local-index.yaml'), 'utf8'), 'apiVersion: v1\nentries:\n  custom: []\n');

    const update = run('bash', [helmWrapper, 'repo', 'update'], { env });
    assert.equal(update.status, 0, update.stderr);
    const list = run('bash', [helmWrapper, 'repo', 'list'], { env });
    assert.equal(list.status, 0, list.stderr);
    assert.match(fs.readFileSync(log, 'utf8'), /^repo list$/m);
    assert.doesNotMatch(fs.readFileSync(log, 'utf8'), /repo add|repo update/);

    const install = run('bash', [helmWrapper, 'install', 'web', 'bitnami/nginx', '--version', '25.2.22', '--namespace', 'web'], { env });
    assert.equal(install.status, 0, install.stderr);
    let calls = fs.readFileSync(log, 'utf8').trim().split('\n');
    const installCall = calls.find(line => line.startsWith('install web '));
    assert.ok(installCall, `install not delegated: ${calls.join(' | ')}`);
    assert.ok(installCall.includes(path.join(charts, 'nginx-25.2.22.tgz')));
    assert.doesNotMatch(installCall, /--version/);

    const oci = run('bash', [helmWrapper, 'upgrade', '--install', 'ngf', 'oci://ghcr.io/nginx/charts/nginx-gateway-fabric', '--version', '1.6.0'], { env });
    assert.equal(oci.status, 0, oci.stderr);
    calls = fs.readFileSync(log, 'utf8').trim().split('\n');
    const ociCall = calls.find(line => line.startsWith('upgrade --install ngf '));
    assert.ok(ociCall.includes(path.join(charts, 'nginx-gateway-fabric-1.6.0.tgz')));
    assert.doesNotMatch(ociCall, /--version/);

    const dest = path.join(dir, 'pulled');
    const pull = run('bash', [helmWrapper, 'pull', 'bitnami/redis', '--version', '28.3.20', '--destination', dest], { env });
    assert.equal(pull.status, 0, pull.stderr);
    assert.ok(fs.existsSync(path.join(dest, 'redis-28.3.20.tgz')));
    assert.match(pull.stdout, /Pulled: redis-28\.3\.20\.tgz/);
    assert.equal(fs.readFileSync(log, 'utf8').trim().split('\n').filter(line => line.startsWith('pull ')).length, 0);

    const untarDest = path.join(dir, 'untarred');
    const untar = run('bash', [helmWrapper, 'pull', 'jetstack/cert-manager', '--untar', '--destination', untarDest], { env });
    assert.equal(untar.status, 0, untar.stderr);
    assert.ok(fs.existsSync(path.join(untarDest, 'Chart.yaml')));
    assert.ok(!fs.existsSync(path.join(untarDest, 'cert-manager-v1.22.0.tgz')));

    const remove = run('bash', [helmWrapper, 'repo', 'remove', 'bitnami'], { env });
    assert.equal(remove.status, 0, remove.stderr);
    assert.doesNotMatch(fs.readFileSync(path.join(configDir, 'repositories.yaml'), 'utf8'), /name: "bitnami"/);
    assert.ok(!fs.existsSync(path.join(cacheDir, 'bitnami-index.yaml')));
    const removeMissing = run('bash', [helmWrapper, 'repo', 'remove', 'bitnami'], { env });
    assert.notEqual(removeMissing.status, 0);

    const delegated = run('bash', [helmWrapper, 'version'], { env });
    assert.equal(delegated.status, 0, delegated.stderr);
    assert.match(fs.readFileSync(log, 'utf8'), /^version$/m);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('offline Docker wrapper serves the cached nginx manifest and delegates everything else', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ckx-offline-docker-'));
  try {
    const bundle = path.join(dir, 'bundle');
    fs.mkdirSync(path.join(bundle, 'manifests'), { recursive: true });
    fs.writeFileSync(path.join(bundle, 'manifests/docker-nginx-1.21.0-manifest.json'), '{"name":"nginx:1.21.0","mediaType":"test"}\n');
    const log = path.join(dir, 'docker-real.log');
    const dockerReal = path.join(dir, 'docker.real');
    fs.writeFileSync(dockerReal, `#!/bin/bash\nprintf '%s\\n' "$*" >> ${JSON.stringify(log)}\nexit 0\n`);
    fs.chmodSync(dockerReal, 0o755);
    const env = { ...process.env, CKX_OFFLINE_DIR: bundle, CKX_DOCKER_REAL: dockerReal };

    for (const ref of ['nginx:1.21.0', 'docker.io/nginx:1.21.0', 'docker.io/library/nginx:1.21.0', 'library/nginx:1.21.0']) {
      const result = run('bash', [dockerWrapper, 'manifest', 'inspect', ref], { env });
      assert.equal(result.status, 0, result.stderr);
      assert.equal(result.stdout, '{"name":"nginx:1.21.0","mediaType":"test"}\n');
    }
    assert.ok(!fs.existsSync(log));

    const other = run('bash', [dockerWrapper, 'manifest', 'inspect', 'busybox:latest'], { env });
    assert.equal(other.status, 0, other.stderr);
    assert.match(fs.readFileSync(log, 'utf8'), /^manifest inspect busybox:latest$/m);

    const ps = run('bash', [dockerWrapper, 'ps', '-a'], { env });
    assert.equal(ps.status, 0, ps.stderr);
    assert.match(fs.readFileSync(log, 'utf8'), /^ps -a$/m);

    fs.rmSync(path.join(bundle, 'manifests/docker-nginx-1.21.0-manifest.json'));
    const fallback = run('bash', [dockerWrapper, 'manifest', 'inspect', 'nginx:1.21.0'], { env });
    assert.equal(fallback.status, 0, fallback.stderr);
    assert.match(fs.readFileSync(log, 'utf8'), /^manifest inspect nginx:1\.21\.0$/m);

    // The wrapper must skip itself (and copies of itself) when locating the
    // real Docker CLI.
    const wrapperSource = fs.readFileSync(dockerWrapper, 'utf8');
    assert.match(wrapperSource, /Offline Docker CLI wrapper/);
    assert.match(wrapperSource, /"\$candidate" -ef "\$0"/);
    assert.match(wrapperSource, /\/usr\/local\/bin\/docker\.real/);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
