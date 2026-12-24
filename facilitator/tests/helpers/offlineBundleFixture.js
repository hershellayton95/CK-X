const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '../../..');

function requiredFiles() {
  return [
    'manifest.json',
    'images/host-images.tar',
    'images/cluster-images.tar',
    'images/jumphost-images.tar',
    'images/workloads-images.tar',
    'helm/index.yaml',
    'helm/jetstack-index.yaml',
    'helm/charts/nginx-25.2.22.tgz',
    'helm/charts/redis-28.3.20.tgz',
    'helm/charts/cert-manager-v1.22.0.tgz',
    'helm/charts/nginx-gateway-fabric-1.6.0.tgz',
    'manifests/metrics-server-components.yaml',
    'manifests/gateway-api-v0.8.0-standard-install.yaml',
    'manifests/gateway-api-v1.2.1-standard-install.yaml',
    'manifests/docker-nginx-1.21.0-manifest.json',
    'docs-site/docs/home/index.html',
    'bin/helm',
    'bin/docker',
    'bin/docker-compose-linux-x86_64',
    'compose/docker-compose.yaml',
    'compose/docker-compose.offline.yaml',
    'compose/docker-compose.session.yaml',
    'compose/docker-compose.session.offline.yaml',
    'registry/docker/registry/v2/repositories/.keep'
  ];
}

function writeChecksums(bundleDir) {
  const lines = [];
  const walk = (dir, prefix = '') => {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))) {
      const rel = prefix ? `${prefix}/${entry.name}` : entry.name;
      if (entry.isDirectory()) {
        walk(path.join(dir, entry.name), rel);
      } else if (rel !== 'SHA256SUMS') {
        const data = fs.readFileSync(path.join(dir, entry.name));
        const hash = crypto.createHash('sha256').update(data).digest('hex');
        lines.push(`${hash}  ./${rel}`);
      }
    }
  };
  walk(bundleDir);
  fs.writeFileSync(path.join(bundleDir, 'SHA256SUMS'), `${lines.join('\n')}\n`);
}

function createBundleFixture() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ckx-offline-bundle-'));
  fs.mkdirSync(path.join(dir, 'registry/docker/registry/v2/repositories'), { recursive: true });
  for (const rel of requiredFiles()) {
    const file = path.join(dir, rel);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    if (rel === 'manifest.json') {
      fs.writeFileSync(file, JSON.stringify({
        formatVersion: 1,
        ckxVersion: '1.1.11-test',
        registry: 'ghcr.io/hershellayton95',
        architecture: 'linux/amd64',
        docs: {
          source: 'https://kubernetes.io/docs/',
          entry: 'docs-site/docs/home/index.html',
          url: '/docs-site/docs/home/',
          pages: 1
        }
      }, null, 2) + '\n');
    } else if (rel === 'manifests/docker-nginx-1.21.0-manifest.json') {
      fs.writeFileSync(file, JSON.stringify({ name: 'nginx:1.21.0', manifests: [] }, null, 2) + '\n');
    } else if (rel.startsWith('bin/')) {
      fs.copyFileSync(path.join(ROOT, 'scripts/offline', path.basename(rel) === 'docker-compose-linux-x86_64' ? 'docker' : path.basename(rel)), file);
      fs.chmodSync(file, 0o755);
    } else {
      fs.writeFileSync(file, `fixture ${rel}\n`);
    }
  }
  if (!fs.existsSync(path.join(dir, 'registry/docker/registry/v2/repositories/.keep'))) {
    // Older fixture layout does not need a file below registry/, only the dir.
  }
  writeChecksums(dir);
  return dir;
}

module.exports = { ROOT, createBundleFixture, writeChecksums };
