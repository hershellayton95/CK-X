const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '../..');
const PUBLIC_DIR = path.join(ROOT, 'app/public');

const VENDORED_ASSETS = [
  'vendor/bootstrap/5.3.2/css/bootstrap.min.css',
  'vendor/bootstrap/5.3.2/js/bootstrap.bundle.min.js',
  'vendor/fontawesome/6.4.0/css/all.min.css',
  'vendor/fontawesome/6.4.0/webfonts/fa-brands-400.ttf',
  'vendor/fontawesome/6.4.0/webfonts/fa-solid-900.woff2',
  'vendor/marked/4.3.0/marked.min.js',
  'vendor/highlight.js/11.7.0/highlight.min.js',
  'vendor/highlight.js/11.7.0/github.min.css',
  'vendor/socket.io-client/4.7.2/socket.io.min.js',
  'vendor/xterm/5.3.0/js/xterm.min.js',
  'vendor/xterm/5.3.0/css/xterm.min.css',
  'vendor/xterm-addon-fit/0.8.0/xterm-addon-fit.min.js',
  'vendor/fonts/jetbrains-mono.css',
  'vendor/fonts/jetbrains-mono/jetbrains-mono-0.woff2'
];

test('vendored browser assets exist and are non-empty', () => {
  for (const rel of VENDORED_ASSETS) {
    const file = path.join(PUBLIC_DIR, rel);
    const stat = fs.statSync(file);
    assert.ok(stat.size > 0, `${rel} should not be empty`);
  }
});

test('HTML pages do not load external CDN assets', () => {
  const htmlFiles = fs.readdirSync(PUBLIC_DIR).filter(name => name.endsWith('.html'));
  assert.ok(htmlFiles.length >= 5);
  const cdnPattern = /(?:src|href)\s*=\s*["'](?:https?:)?\/\/(?:cdn\.|cdnjs\.|unpkg\.|fonts\.googleapis|fonts\.gstatic|cdn\.jsdelivr)/i;
  for (const name of htmlFiles) {
    const html = fs.readFileSync(path.join(PUBLIC_DIR, name), 'utf8');
    assert.doesNotMatch(html, cdnPattern, `${name} still references a CDN`);
  }
});

test('all local stylesheet, script and font references resolve', () => {
  const htmlFiles = fs.readdirSync(PUBLIC_DIR).filter(name => name.endsWith('.html'));
  for (const name of htmlFiles) {
    const html = fs.readFileSync(path.join(PUBLIC_DIR, name), 'utf8');
    const refs = [...html.matchAll(/(?:src|href)\s*=\s*["'](\/[^"'{}]+)["']/g)].map(match => match[1]);
    for (const ref of refs) {
      assert.ok(fs.existsSync(path.join(PUBLIC_DIR, ref.slice(1))), `${name} references missing ${ref}`);
    }
  }

  const vendorDir = path.join(PUBLIC_DIR, 'vendor');
  const cssFiles = [];
  const walk = dir => {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) walk(full);
      else if (entry.name.endsWith('.css')) cssFiles.push(full);
    }
  };
  walk(vendorDir);
  assert.ok(cssFiles.length >= 3);
  for (const cssFile of cssFiles) {
    const css = fs.readFileSync(cssFile, 'utf8');
    assert.doesNotMatch(css, /url\(\s*["']?https?:/i, `${cssFile} still loads a remote asset`);
    for (const match of css.matchAll(/url\(\s*["']?([^"')]+)["']?\s*\)/g)) {
      const ref = match[1];
      if (ref.startsWith('data:') || ref.startsWith('#')) continue;
      const resolved = path.resolve(path.dirname(cssFile), ref);
      assert.ok(fs.existsSync(resolved), `${path.relative(ROOT, cssFile)} references missing ${ref}`);
    }
  }
});

test('answers page loads the pinned marked 4.3.0 build', () => {
  const html = fs.readFileSync(path.join(PUBLIC_DIR, 'answers.html'), 'utf8');
  assert.match(html, /\/vendor\/marked\/4\.3\.0\/marked\.min\.js/);
  const marked = fs.readFileSync(path.join(PUBLIC_DIR, 'vendor/marked/4.3.0/marked.min.js'), 'utf8');
  assert.match(marked, /setOptions/);
});
