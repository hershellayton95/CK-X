const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const ROOT = path.resolve(__dirname, '../..');
const FACILITATOR_DIR = path.join(ROOT, 'facilitator');

function read(rel) {
  return fs.readFileSync(path.join(ROOT, rel), 'utf8');
}

test('offline config defaults and env overrides', () => {
  const script = `
    const config = require('./src/config');
    console.log(JSON.stringify(config.offline));
  `;
  const base = spawnSync(process.execPath, ['-e', script], {
    cwd: FACILITATOR_DIR,
    env: { ...process.env, CKX_OFFLINE: '', CKX_OFFLINE_DIR: '', CKX_OFFLINE_HOST_DIR: '', CKX_OFFLINE_REGISTRY: '' },
    encoding: 'utf8'
  });
  assert.equal(base.status, 0, base.stderr);
  assert.deepEqual(JSON.parse(base.stdout.trim()), {
    enabled: false,
    dir: '/opt/ckx-offline',
    hostDir: '',
    registry: 'offline-registry:5000'
  });

  const enabled = spawnSync(process.execPath, ['-e', script], {
    cwd: FACILITATOR_DIR,
    env: {
      ...process.env,
      CKX_OFFLINE: 'true',
      CKX_OFFLINE_DIR: '/custom/offline',
      CKX_OFFLINE_HOST_DIR: '/host/bundle',
      CKX_OFFLINE_REGISTRY: 'my-registry:5000'
    },
    encoding: 'utf8'
  });
  assert.equal(enabled.status, 0, enabled.stderr);
  assert.deepEqual(JSON.parse(enabled.stdout.trim()), {
    enabled: true,
    dir: '/custom/offline',
    hostDir: '/host/bundle',
    registry: 'my-registry:5000'
  });
});

function serviceBlock(compose, name) {
  const marker = `\n  ${name}:\n`;
  const start = compose.indexOf(marker);
  if (start === -1) return undefined;
  const rest = compose.slice(start + marker.length);
  const next = rest.search(/\n  [a-z0-9-]+:\n/);
  return next === -1 ? rest : rest.slice(0, next);
}

test('root offline compose adds a read-only internal registry and never pulls', () => {
  const compose = read('docker-compose.offline.yaml');
  assert.match(compose, /offline-registry:/);
  assert.match(compose, /image: registry:2/);
  assert.match(compose, /:\/var\/lib\/registry:ro/);
  assert.doesNotMatch(compose, /ports:/);
  for (const service of ['remote-desktop', 'webapp', 'nginx', 'remote-terminal', 'redis', 'docker-socket-proxy', 'jumphost', 'k8s-api-server', 'facilitator']) {
    const block = serviceBlock(compose, service);
    assert.ok(block, `missing ${service}`);
    assert.match(block, /pull_policy: never/, `${service} should not pull`);
  }
  assert.ok((compose.match(/pull_policy: never/g) || []).length >= 9);
  assert.match(compose, /CKX_OFFLINE: "true"/);
  assert.match(compose, /CKX_OFFLINE_DIR: \/opt\/ckx-offline/);
  assert.match(compose, /CKX_OFFLINE_REGISTRY: \$\{CKX_OFFLINE_REGISTRY:-offline-registry:5000\}/);
  assert.match(compose, /CKX_OFFLINE_HOST_DIR/);
  for (const service of ['jumphost', 'k8s-api-server', 'facilitator']) {
    const block = serviceBlock(compose, service);
    assert.match(block, /CKX_OFFLINE_HOST_DIR/, `${service} needs host bundle path`);
    assert.match(block, /:\/opt\/ckx-offline:ro/, `${service} should mount the bundle`);
  }
  for (const service of ['remote-desktop', 'webapp', 'remote-terminal', 'jumphost', 'k8s-api-server', 'facilitator']) {
    assert.match(serviceBlock(compose, service), /HTTP_PROXY: ""|offline-proxy-clear/, `${service} should clear proxies`);
  }
  assert.match(serviceBlock(compose, 'webapp'), /CKX_DOCS_URL: \/docs-site\/docs\/home\//);
  assert.match(serviceBlock(compose, 'remote-desktop'), /CKX_DOCS_URL: http:\/\/nginx\/docs-site\/docs\/home\//);
  assert.match(serviceBlock(compose, 'nginx'), /docs-site:\/opt\/ckx-offline\/docs-site:ro/);
  assert.match(compose, /ckx-offline-registry:\n    name: ckx-offline-registry/);
});

test('session offline compose mounts the bundle and joins the internal registry', () => {
  const compose = read('facilitator/docker-compose.session.offline.yaml');
  assert.match(compose, /HTTP_PROXY: ""/);
  assert.match(compose, /CKX_OFFLINE: "true"/);
  for (const service of ['remote-desktop', 'remote-terminal', 'k8s-api-server', 'jumphost']) {
    const block = serviceBlock(compose, service);
    assert.ok(block, `missing ${service}`);
    assert.match(block, /pull_policy: never/);
  }
  for (const service of ['k8s-api-server', 'jumphost']) {
    const block = serviceBlock(compose, service);
    assert.match(block, /CKX_OFFLINE_HOST_DIR/, `${service} needs host bundle path`);
    assert.match(block, /:\/opt\/ckx-offline:ro/, `${service} should mount the bundle`);
    assert.match(block, /ckx-offline-registry: \{\}/, `${service} should join the offline registry network`);
  }
  assert.match(compose, /ckx-offline-registry:\n    external: true/);
  const remoteDesktop = serviceBlock(compose, 'remote-desktop');
  assert.match(remoteDesktop, /CKX_OFFLINE: "true"/);
  assert.match(remoteDesktop, /CKX_DOCS_URL: http:\/\/nginx\/docs-site\/docs\/home\//);
});

test('documents and env example cover offline mode', () => {
  const envExample = read('.env.example');
  for (const key of ['CKX_OFFLINE=false', 'CKX_OFFLINE_HOST_DIR=', 'CKX_OFFLINE_DIR=/opt/ckx-offline', 'CKX_OFFLINE_REGISTRY=offline-registry:5000']) {
    assert.ok(envExample.includes(key), `missing ${key}`);
  }
  const offlineDoc = read('docs/guides/offline.md');
  for (const term of ['offline-bundle.sh export', 'install.sh --offline --bundle', 'compose-deploy.sh --offline --bundle', 'Linux/amd64', '--no-build --pull never']) {
    assert.ok(offlineDoc.includes(term), `docs/guides/offline.md missing ${term}`);
  }
  assert.match(read('README.md'), /docs\/guides\/offline\.md/);
  assert.match(read('docs/guides/proxy.md'), /docs\/offline\.md|offline\.md/);
  assert.match(read('docs/guides/multisession.md'), /offline\.md/);
});

test('offline documentation snapshot is served locally and wired into the exam UI', () => {
  const nginxConf = read('nginx/default.conf');
  assert.match(nginxConf, /location = \/docs-site/);
  assert.match(nginxConf, /absolute_redirect off;/);
  assert.match(nginxConf, /alias \/opt\/ckx-offline\/docs-site\//);

  const routes = read('app/services/route-service.js');
  assert.match(routes, /\/api\/ui-config/);
  assert.match(routes, /CKX_ONLINE_DOCS_URL/);
  assert.match(routes, /onlineDocsUrl/);
  assert.match(routes, /CKX_DOCS_URL/);
  assert.match(routes, /https:\/\/kubernetes\.io\/docs\/home\//);

  const examHtml = read('app/public/exam.html');
  assert.match(examHtml, /id="kubernetesDocsLink"/);
  assert.match(examHtml, /id="kubernetesOnlineDocsLink"/);
  assert.match(examHtml, /Kubernetes Documentation \(Online\)/);
  assert.match(examHtml, /https:\/\/kubernetes\.io\/docs\/home\//);

  const examJs = read('app/public/js/exam.js');
  assert.match(examJs, /api\/ui-config/);
  assert.match(examJs, /Kubernetes Documentation \(Offline\)/);
  assert.match(examJs, /onlineDocsUrl/);
  assert.match(examJs, /onlineDocsItem\.hidden = false/);

  const firefoxStartup = read('remote-desktop/startup.sh');
  assert.match(firefoxStartup, /Kubernetes Documentation \(Offline\)/);
  assert.match(firefoxStartup, /Kubernetes Documentation \(Online\)/);
  assert.match(firefoxStartup, /CKX_ONLINE_DOCS_URL/);
  assert.match(read('docker-compose.yaml'), /nginx:[\s\S]*?- ckx-sessions/);

  assert.match(read('docs/guides/offline.md'), /Kubernetes Documentation \(Offline\)/);
  assert.match(read('docs/guides/offline.md'), /Kubernetes Documentation \(Online\)/);
});
