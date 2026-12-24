#!/usr/bin/env python3
"""Mirror the English Kubernetes documentation for offline CK-X bundles.

Downloads the English /docs/ pages listed in kubernetes.io's sitemap plus the
page assets they reference, then rewrites internal links to be served from
/docs-site/. Uses only the Python standard library.
"""

import argparse
import base64
import concurrent.futures
import gzip
import hashlib
import html
import json
import os
import posixpath
import re
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

BASE_URL = "https://kubernetes.io"
SITEMAP_URL = f"{BASE_URL}/en/sitemap.xml"
START_PATHS = ("/docs/home/",)
EXTRA_PAGE_PATHS = ("/search/",)
SITE_PREFIX = "/docs-site"
# SHA-512 SRI hash published by code.jquery.com for jquery-3.7.1.min.js.
JQUERY_SHA512 = "v2CJ7UaYy4JwqLDIrZUI/4hqeoQieOmAZNXBeQyjo21dadnwR+8ZaIJVT8EE2iyI61OV8e6M8PP2/4hpQINQ/g=="
# (source URL, local path relative to output, local CSS asset dir, expected SRI)
VENDOR_ASSETS = (
    ("https://code.jquery.com/jquery-3.7.1.min.js", "assets/vendor/jquery-3.7.1.min.js", None, JQUERY_SHA512),
    (
        "https://cdn.jsdelivr.net/npm/mermaid@9.3.0/dist/mermaid.min.js",
        "assets/vendor/mermaid-9.3.0.min.js",
        None,
        None,
    ),
    (
        "https://cdn.jsdelivr.net/npm/katex@0.16.10/dist/katex.min.css",
        "assets/vendor/katex-0.16.10/katex.min.css",
        "assets/vendor/katex-0.16.10",
        None,
    ),
    (
        "https://cdn.jsdelivr.net/npm/katex@0.16.10/dist/katex.min.js",
        "assets/vendor/katex-0.16.10/katex.min.js",
        None,
        None,
    ),
    (
        "https://cdn.jsdelivr.net/npm/katex@0.16.10/dist/contrib/auto-render.min.js",
        "assets/vendor/katex-0.16.10/contrib/auto-render.min.js",
        None,
        None,
    ),
    (
        "https://cdnjs.cloudflare.com/ajax/libs/iframe-resizer/4.3.9/iframeResizer.min.js",
        "assets/vendor/iframeResizer-4.3.9.min.js",
        None,
        None,
    ),
)
VENDOR_URLS = {source: f"{SITE_PREFIX}/{rel}" for source, rel, _, _ in VENDOR_ASSETS}

ASSET_PREFIXES = (
    "scss/",
    "css/",
    "js/",
    "images/",
    "icons/",
    "fonts/",
    "webfonts/",
    "assets/",
    "pagefind/",
    "search/",
    "examples/",
)
ASSET_ROOT_FILES = ("manifest.webmanifest", "favicon.ico", "robots.txt")

USER_AGENT = "Mozilla/5.0 (compatible; CKX-offline-docs-mirror/1.0)"

LOC_RE = re.compile(r"<loc>(.*?)</loc>", re.IGNORECASE)
ATTR_RE = re.compile(
    r"""(?i)(\b(?:href|src)\s*=\s*)("[^"]*"|'[^']*'|[^\s"'=<>`]+)"""
)
SEARCH_PAGE_ATTR_RE = re.compile(
    r"""(?i)(\bdata-search-page\s*=\s*)("[^"]*"|'[^']*'|[^\s"'=<>`]+)"""
)
CSS_URL_RE = re.compile(r"""(?i)(url\(\s*)(["']?)([^)"']+)(\2\s*\))""")
INTEGRITY_ATTR_RE = re.compile(
    r"""(?i)\s+\bintegrity\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+)"""
)
OPEN_TAG_RE = re.compile(r"(?s)<[a-zA-Z][^>]*>")
MANIFEST_URL_RE = re.compile(r'"(/[^"]+)"')
RAW_ELEMENT_RE = re.compile(r"(?is)<(script|style)\b[^>]*>.*?</\1\s*>")
COMMENT_RE = re.compile(r"(?s)<!--.*?-->")
PROTECTED_BLOCK_RE = re.compile(
    r"(?is)<(script|style)\b[^>]*>.*?</\1\s*>|<!--.*?-->"
)
OPENING_TAG_RE = re.compile(r"<[^>]*>", re.S)
EXTERNAL_SCRIPT_RE = re.compile(
    r"""<script\b[^>]*\bsrc\s*=\s*["']?(?:https?:)?//(?:www\.)?googletagmanager\.com/[^>]*>\s*</script>""",
    re.IGNORECASE,
)
INLINE_GTAG_RE = re.compile(
    r"""<script\b(?![^>]*\bsrc\s*=)[^>]*>(?:(?!</script>).)*?\bgtag\s*\((?:.*?)</script>""",
    re.IGNORECASE | re.DOTALL,
)


def log(message):
    print(message, file=sys.stderr, flush=True)


def fetch(url, retries=3):
    last_error = None
    for attempt in range(1, retries + 1):
        request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return response.read()
        except (urllib.error.URLError, TimeoutError, OSError) as error:
            last_error = error
            if attempt < retries:
                time.sleep(attempt)
    raise RuntimeError(f"failed to fetch {url}: {last_error}")


def safe_url_path(path):
    """Normalize a URL path and reject traversal outside the site root."""
    if not path.startswith("/"):
        return None
    normalized = posixpath.normpath(path)
    if normalized == ".":
        normalized = "/"
    if path.endswith("/") and normalized != "/":
        normalized += "/"
    if normalized.startswith("//"):
        return None
    if any(part == ".." for part in normalized.split("/")):
        return None
    return normalized


def local_rel_for(path):
    clean = path.lstrip("/")
    if path.endswith("/"):
        return clean + "index.html"
    last = clean.rsplit("/", 1)[-1]
    if "." in last:
        return clean
    return clean + "/index.html"


def served_url_for_docs(path):
    clean = path.lstrip("/")
    if not clean:
        return SITE_PREFIX + "/"
    if not path.endswith("/"):
        clean += "/"
    return f"{SITE_PREFIX}/{clean}"


def is_asset_path(path):
    clean = path.lstrip("/")
    if clean in ASSET_ROOT_FILES:
        return True
    if any(clean.startswith(prefix) for prefix in ASSET_PREFIXES):
        return True
    # Images, scripts, stylesheets, and sample files can also live below
    # /docs/ next to the pages that reference them.
    if clean.startswith("docs/"):
        last = clean.rsplit("/", 1)[-1]
        return "." in last and not last.lower().endswith((".html", ".htm"))
    return False


def internal_path(value, base_path=None):
    """Return (path, suffix) for URLs on kubernetes.io, else None."""
    raw = value.strip()
    if not raw or raw.startswith("#") or raw.startswith("//"):
        return None
    lowered = raw.lower()
    if lowered.startswith(("data:", "mailto:", "javascript:", "tel:")):
        return None

    parsed = urllib.parse.urlsplit(raw)
    suffix = ""
    if parsed.query:
        suffix += "?" + parsed.query
    if parsed.fragment:
        suffix += "#" + parsed.fragment

    if parsed.scheme:
        if parsed.scheme.lower() not in ("http", "https"):
            return None
        if parsed.netloc.lower() not in ("kubernetes.io", "www.kubernetes.io"):
            return None
        path = parsed.path or "/"
    elif parsed.netloc:
        return None
    elif parsed.path.startswith("/"):
        path = parsed.path
    elif base_path is not None:
        joined = urllib.parse.urlsplit(urllib.parse.urljoin(f"{BASE_URL}{base_path}", raw))
        if joined.netloc.lower() not in ("kubernetes.io", "www.kubernetes.io"):
            return None
        path = joined.path or "/"
        suffix = ("?" + joined.query if joined.query else "") + (
            "#" + joined.fragment if joined.fragment else ""
        )
    else:
        return None

    normalized = safe_url_path(path)
    if normalized is None:
        return None
    return normalized, suffix


def lookup_docs(path, docs_map):
    if path in docs_map:
        return docs_map[path]
    if path.endswith("/") and path[:-1] in docs_map:
        return docs_map[path[:-1]]
    if not path.endswith("/") and path + "/" in docs_map:
        return docs_map[path + "/"]
    return None


def rewrite_value(value, docs_map, asset_map, base_path=None):
    stripped = value.strip()
    # Keep already-local snapshot URLs stable if a page is rewritten again.
    if stripped == SITE_PREFIX or stripped.startswith((SITE_PREFIX + "/", SITE_PREFIX + "?", SITE_PREFIX + "#")):
        return value
    for source, local in VENDOR_URLS.items():
        if stripped == source or stripped.startswith(source + "?"):
            return local + stripped[len(source):]
    parsed = internal_path(value, base_path)
    if parsed is None:
        return value
    path, suffix = parsed

    docs_target = lookup_docs(path, docs_map)
    if docs_target is not None:
        return docs_target + suffix

    if path in asset_map:
        return asset_map[path] + suffix

    if is_asset_path(path) or path.startswith("/docs/"):
        # Keep docs and asset links local even when a single file could not be
        # mirrored, so pages never probe the internet while offline.
        return f"{SITE_PREFIX}/{path.lstrip('/')}{suffix}"

    # Paths outside the mirrored docs/assets (blog, training, locales, ...)
    # stay external instead of falling through to CK-X's SPA catch-all.
    return f"{BASE_URL}{path}{suffix}"


def html_markup_only(text):
    """Drop script contents and comments so JS is not mistaken for markup."""
    text = RAW_ELEMENT_RE.sub(
        lambda match: OPENING_TAG_RE.match(match.group(0)).group(0)
        if match.group(1).lower() == "script"
        else match.group(0),
        text,
    )
    return COMMENT_RE.sub("", text)


def extract_html_references(text):
    markup = html_markup_only(text)
    refs = []
    for match in ATTR_RE.finditer(markup):
        token = match.group(2)
        if len(token) >= 2 and token[0] in ("'", '"') and token[-1] == token[0]:
            token = token[1:-1]
        refs.append(html.unescape(token))
    for match in CSS_URL_RE.finditer(markup):
        refs.append(html.unescape(match.group(3).strip()))
    return refs


def extract_css_references(text, css_path):
    refs = []
    for match in CSS_URL_RE.finditer(text):
        value = html.unescape(match.group(3).strip())
        parsed = internal_path(value, css_path)
        if parsed is not None:
            refs.append(parsed[0])
    return refs


def rewrite_html_fragment(text, docs_map, asset_map, current_path):
    # Rewritten CSS assets change bytes, which invalidates upstream SRI hashes.
    # Strip integrity attributes from local tags so browsers accept them.
    text = OPEN_TAG_RE.sub(
        lambda match: INTEGRITY_ATTR_RE.sub("", match.group(0)), text
    )

    def replace_attr(match):
        prefix = match.group(1)
        token = match.group(2)
        quote = ""
        if len(token) >= 2 and token[0] in ("'", '"') and token[-1] == token[0]:
            quote = token[0]
            value = token[1:-1]
        else:
            value = token
        new_value = rewrite_value(html.unescape(value), docs_map, asset_map, current_path)
        return f"{prefix}{quote}{new_value}{quote}"

    text = ATTR_RE.sub(replace_attr, text)

    def replace_search_page(match):
        prefix = match.group(1)
        token = match.group(2)
        quote = ""
        if len(token) >= 2 and token[0] in ("'", '"') and token[-1] == token[0]:
            quote = token[0]
            value = token[1:-1]
        else:
            value = token
        stripped = html.unescape(value).strip()
        if stripped == "/search/" or stripped.startswith("/search/?"):
            return f"{prefix}{quote}{SITE_PREFIX}{stripped}{quote}"
        return match.group(0)

    text = SEARCH_PAGE_ATTR_RE.sub(replace_search_page, text)

    def replace_css(match):
        prefix, quote, value, suffix = match.groups()
        new_value = rewrite_value(html.unescape(value.strip()), docs_map, asset_map, current_path)
        return f"{prefix}{quote}{new_value}{suffix}"

    return CSS_URL_RE.sub(replace_css, text)


def rewrite_html(text, docs_map, asset_map, current_path):
    # Offline bundles must not load analytics or external CDN scripts.
    text = EXTERNAL_SCRIPT_RE.sub("", text)
    text = INLINE_GTAG_RE.sub("", text)

    # Never rewrite JS inside <script>/<style> blocks or HTML comments.
    parts = []
    position = 0
    for match in PROTECTED_BLOCK_RE.finditer(text):
        parts.append(rewrite_html_fragment(text[position:match.start()], docs_map, asset_map, current_path))
        block = match.group(0)
        opening = OPENING_TAG_RE.match(block)
        if opening and not block.startswith("<!--"):
            block = (
                rewrite_html_fragment(opening.group(0), docs_map, asset_map, current_path)
                + block[opening.end():]
            )
        parts.append(block)
        position = match.end()
    parts.append(rewrite_html_fragment(text[position:], docs_map, asset_map, current_path))
    return "".join(parts)


def rewrite_css(text, asset_map, css_path):
    def replace_url(match):
        prefix, quote, raw_value, suffix = match.groups()
        parsed = internal_path(html.unescape(raw_value.strip()), css_path)
        if parsed is None:
            return match.group(0)
        path, url_suffix = parsed
        if is_asset_path(path) and path in asset_map:
            return f"{prefix}{quote}{asset_map[path]}{url_suffix}{suffix}"
        return match.group(0)

    return CSS_URL_RE.sub(replace_url, text)


def rewrite_manifest(text, asset_map):
    def replace_path(match):
        value = match.group(1)
        path = safe_url_path(urllib.parse.urlsplit(value).path)
        if path and is_asset_path(path) and path in asset_map:
            return f'"{asset_map[path]}"'
        return match.group(0)

    return MANIFEST_URL_RE.sub(replace_path, text)


def discover_asset_paths(refs, base_path=None):
    assets = set()
    for value in refs:
        parsed = internal_path(value, base_path)
        if parsed is None:
            continue
        path, _ = parsed
        if is_asset_path(path):
            assets.add(path)
    return assets


OFFLINE_SEARCH_SCRIPT = r'''(function () {
  document.cookie = "can_google=false; path=/; SameSite=Lax";
  var pagefindPromise = null;
  var urlMapPromise = null;

  function loadPagefind() {
    if (!pagefindPromise) {
      pagefindPromise = import("/docs-site/pagefind/pagefind.js").then(function (mod) {
        var instance = mod.createInstance({ basePath: "/docs-site/pagefind/", noWorker: true });
        return instance.init().then(function () { return instance; });
      });
    }
    return pagefindPromise;
  }

  function loadUrlMap() {
    if (!urlMapPromise) {
      urlMapPromise = fetch("/docs-site/pagefind/offline-url-map.json").then(function (response) {
        return response.json();
      });
    }
    return urlMapPromise;
  }

  function make(tag, className, text) {
    var node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }

  function updateQuery(query) {
    var params = new URLSearchParams(window.location.search);
    if (query) params.set("q", query);
    else params.delete("q");
    var value = params.toString();
    history.replaceState(null, "", window.location.pathname + (value ? "?" + value : ""));
  }

  async function runSearch(container, query) {
    container.innerHTML = "";
    if (!query.trim()) {
      container.appendChild(make("p", "text-muted", "Type a term to search the Kubernetes documentation."));
      return;
    }
    container.appendChild(make("p", "text-muted", "Searching..."));
    try {
      var pagefind = await loadPagefind();
      var urlMap = await loadUrlMap();
      var response = await pagefind.search(query);
      var matches = [];
      for (var i = 0; i < response.results.length && matches.length < 20; i++) {
        var result = response.results[i];
        var knownUrl = urlMap[result.id];
        if (!knownUrl || knownUrl.indexOf("/docs/") !== 0) continue;
        var data;
        try {
          data = await result.data();
        } catch (error) {
          continue;
        }
        var dataUrl = data.url || "";
        if (dataUrl.indexOf("/docs-site/docs/") === 0) {
          data.url = dataUrl;
        } else if (dataUrl.indexOf("/docs/") === 0) {
          data.url = "/docs-site" + dataUrl;
        } else {
          continue;
        }
        matches.push(data);
      }
      container.innerHTML = "";
      if (!matches.length) {
        container.appendChild(make("p", "text-muted", "No documentation pages matched your search."));
        return;
      }
      var list = make("div", "list-group");
      matches.forEach(function (item) {
        var link = make("a", "list-group-item list-group-item-action");
        link.href = item.url;
        link.appendChild(make("strong", "", (item.meta && item.meta.title) || item.url));
        var excerpt = make("div", "small text-muted");
        excerpt.innerHTML = item.excerpt || "";
        link.appendChild(excerpt);
        list.appendChild(link);
      });
      container.appendChild(list);
    } catch (error) {
      container.innerHTML = "";
      container.appendChild(make("p", "text-danger", "Offline search index could not be loaded."));
      console.error(error);
    }
  }

  window.renderPageFindSearchResults = function () {
    var box = document.getElementById("search");
    if (!box) return;
    box.style.display = "block";
    box.innerHTML = "";
    var input = document.querySelector(".td-search-input[data-search-page]");
    var params = new URLSearchParams(window.location.search);
    var initial = params.get("q") || "";
    var results = make("div");
    var timer = null;
    function schedule() {
      var query = input ? input.value : initial;
      updateQuery(query);
      clearTimeout(timer);
      timer = setTimeout(function () { runSearch(results, query); }, 180);
    }
    if (input) {
      input.value = initial;
      input.addEventListener("input", schedule);
    }
    box.appendChild(results);
    runSearch(results, initial);
  };
  window.renderGoogleSearchResults = window.renderPageFindSearchResults;
})();
'''


def mirror_pagefind(output, workers):
    """Mirror the English Pagefind index and vendored search runtime."""
    out = output / "pagefind"
    out.mkdir(parents=True, exist_ok=True)
    fixed_files = (
        "pagefind.js",
        "pagefind-ui.js",
        "pagefind-ui.css",
        "pagefind-worker.js",
    )
    for name in fixed_files:
        (out / name).write_bytes(fetch(f"{BASE_URL}/pagefind/{name}"))

    entry_data = json.loads(fetch(f"{BASE_URL}/pagefind/pagefind-entry.json").decode("utf-8"))
    english = entry_data.get("languages", {}).get("en")
    if not english or not english.get("hash"):
        raise RuntimeError("English Pagefind index missing from pagefind-entry.json")
    entry_data["languages"] = {"en": english}
    (out / "pagefind-entry.json").write_text(
        json.dumps(entry_data, separators=(",", ":")), encoding="utf-8"
    )

    wasm_name = f"wasm.{english.get('wasm') or 'en'}.pagefind"
    (out / wasm_name).write_bytes(fetch(f"{BASE_URL}/pagefind/{wasm_name}"))

    meta_name = f"pagefind.{english['hash']}.pf_meta"
    meta_bytes = fetch(f"{BASE_URL}/pagefind/{meta_name}")
    (out / meta_name).write_bytes(meta_bytes)

    meta_raw = gzip.decompress(meta_bytes)
    if meta_raw.startswith(b"pagefind_dcd"):
        meta_raw = meta_raw[12:]
    # Pagefind stores fragment hashes first (in page order), followed by index
    # chunk hashes in the word map. The entry page_count gives the split point.
    all_hashes = list(dict.fromkeys(m.decode() for m in re.findall(rb"en_[0-9a-f]{7}", meta_raw)))
    page_count = int(english.get("page_count") or 0)
    if page_count <= 0 or page_count > len(all_hashes):
        raise RuntimeError(f"Unexpected English Pagefind page count: {page_count}")
    fragment_hashes = all_hashes[:page_count]
    index_hashes = all_hashes[page_count:]

    tasks = []
    for value in fragment_hashes:
        tasks.append((f"fragment/{value}.pf_fragment", "fragment", value))
    for value in index_hashes:
        tasks.append((f"index/{value}.pf_index", "index", value))

    def download(item):
        relative, folder, value = item
        try:
            data = fetch(f"{BASE_URL}/pagefind/{relative}")
        except RuntimeError as error:
            return relative, str(error)
        dest = out / folder / f"{value}.pf_{'fragment' if folder == 'fragment' else 'index'}"
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
        return relative, None

    missing = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
        futures = [pool.submit(download, item) for item in tasks]
        for future in concurrent.futures.as_completed(futures):
            relative, error = future.result()
            if error:
                missing.append(relative)
                log(f"[warn] pagefind {relative}: {error}")
    missing_set = set(missing)
    url_map = {}
    for folder in (out / "fragment").glob("*.pf_fragment"):
        try:
            raw = gzip.decompress(folder.read_bytes())
            if raw.startswith(b"pagefind_dcd"):
                raw = raw[12:]
            data = json.loads(raw)
        except (OSError, ValueError):
            continue
        if data.get("url"):
            url_map[folder.stem] = data["url"]
    (out / "offline-url-map.json").write_text(
        json.dumps(url_map, separators=(",", ":")), encoding="utf-8"
    )
    return {
        "fragments": len([t for t in tasks if t[1] == "fragment" and t[0] not in missing_set]),
        "indexChunks": len([t for t in tasks if t[1] == "index" and t[0] not in missing_set]),
        "urlMap": len(url_map),
        "missing": sorted(missing),
    }


def vendor_external_assets(output):
    """Download pinned CDN dependencies and their CSS-referenced fonts."""
    vendored = []
    for source_url, rel, css_dir, expected_sri in VENDOR_ASSETS:
        data = fetch(source_url)
        if expected_sri:
            actual_sri = base64.b64encode(hashlib.sha512(data).digest()).decode()
            if actual_sri != expected_sri:
                raise RuntimeError(f"SRI verification failed for {source_url}")
        dest = output / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        if rel.endswith(".css"):
            text = data.decode("utf-8", errors="replace")
            source_parts = urllib.parse.urlsplit(source_url)
            source_dir = posixpath.dirname(source_parts.path)

            def replace_url(match):
                prefix, quote, value, suffix = match.groups()
                raw = html.unescape(value.strip())
                if not raw or raw.startswith(("data:", "#")):
                    return match.group(0)
                resolved = urllib.parse.urljoin(source_url, raw)
                parsed = urllib.parse.urlsplit(resolved)
                if parsed.netloc != source_parts.netloc:
                    return match.group(0)
                rel_path = posixpath.relpath(parsed.path, source_dir)
                if rel_path.startswith(".."):
                    return match.group(0)
                local_rel = posixpath.normpath(posixpath.join(css_dir, rel_path))
                if local_rel.startswith(".."):
                    return match.group(0)
                child_dest = output / local_rel
                if not child_dest.exists():
                    child_dest.parent.mkdir(parents=True, exist_ok=True)
                    child_dest.write_bytes(fetch(f"https://{parsed.netloc}{parsed.path}"))
                url_suffix = ("?" + parsed.query if parsed.query else "") + (
                    "#" + parsed.fragment if parsed.fragment else ""
                )
                return f"{prefix}{quote}{SITE_PREFIX}/{local_rel}{url_suffix}{suffix}"

            dest.write_text(CSS_URL_RE.sub(replace_url, text), encoding="utf-8")
        else:
            dest.write_bytes(data)
        vendored.append(rel)
    return vendored


def sitemap_docs_urls():
    raw = fetch(SITEMAP_URL).decode("utf-8", errors="replace")
    urls = []
    for loc in LOC_RE.findall(raw):
        loc = html.unescape(loc.strip())
        parsed = urllib.parse.urlsplit(loc)
        if parsed.netloc.lower() not in ("kubernetes.io", "www.kubernetes.io"):
            continue
        if not parsed.path.startswith("/docs/"):
            continue
        path = safe_url_path(parsed.path)
        if path is None:
            continue
        urls.append(f"{BASE_URL}{path}")
    for path in START_PATHS + EXTRA_PAGE_PATHS:
        urls.append(f"{BASE_URL}{path}")
    seen = set()
    unique = []
    for url in urls:
        key = urllib.parse.urlsplit(url).path
        if key not in seen:
            seen.add(key)
            unique.append(url)
    return unique


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, help="Directory for the static docs snapshot")
    parser.add_argument(
        "--workers",
        type=int,
        default=int(os.environ.get("CKX_DOCS_WORKERS", "12")),
        help="Concurrent download workers (default: 12)",
    )
    args = parser.parse_args()

    output = Path(args.output).resolve()
    output.mkdir(parents=True, exist_ok=True)

    log(f"Fetching sitemap from {SITEMAP_URL}")
    page_urls = sitemap_docs_urls()
    if not page_urls:
        log("No documentation URLs found in sitemap")
        return 1

    log(f"Mirroring {len(page_urls)} documentation pages")
    docs_map = {}
    asset_candidates = set()
    asset_lock = threading.Lock()
    failed_pages = []

    def download_page(url):
        path = urllib.parse.urlsplit(url).path
        rel = local_rel_for(path)
        try:
            data = fetch(url)
        except RuntimeError as error:
            return path, rel, None, str(error)
        dest = output / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
        text = data.decode("utf-8", errors="replace")
        assets = discover_asset_paths(extract_html_references(text), path)
        with asset_lock:
            asset_candidates.update(assets)
        return path, rel, served_url_for_docs(path), None

    with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as pool:
        futures = [pool.submit(download_page, url) for url in page_urls]
        done = 0
        for future in concurrent.futures.as_completed(futures):
            done += 1
            path, rel, served, error = future.result()
            if error:
                failed_pages.append(path)
                log(f"[warn] {error}")
            else:
                docs_map[path] = served
            if done % 50 == 0 or done == len(page_urls):
                log(f"  pages {done}/{len(page_urls)}")

    if failed_pages:
        retry_paths = sorted(failed_pages)
        log(f"Retrying {len(retry_paths)} failed documentation page(s)")
        failed_pages.clear()
        time.sleep(2)
        for path in retry_paths:
            retried_path, rel, served, error = download_page(f"{BASE_URL}{path}")
            if error:
                failed_pages.append(retried_path)
                log(f"[warn] {error}")
            else:
                docs_map[retried_path] = served

    if "/docs/home/" not in docs_map:
        log("Documentation home page could not be downloaded")
        return 1

    asset_map = {}
    missing_assets = set()
    asset_lock = threading.Lock()

    def download_assets(paths):
        def download_asset(path):
            url = f"{BASE_URL}{path}"
            try:
                data = fetch(url)
            except RuntimeError as error:
                return path, None, str(error), None
            rel = path.lstrip("/")
            dest = output / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(data)
            discovered = []
            if path.endswith(".css") or path.endswith(".min.css"):
                text = data.decode("utf-8", errors="replace")
                discovered = extract_css_references(text, path)
            return path, served_url_for_docs(path) if path.endswith("/") else f"{SITE_PREFIX}/{rel}", None, discovered

        new_assets = set()
        with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as pool:
            futures = [pool.submit(download_asset, path) for path in sorted(paths)]
            for future in concurrent.futures.as_completed(futures):
                path, served, error, discovered = future.result()
                if error:
                    missing_assets.add(path)
                    log(f"[warn] {error}")
                    continue
                asset_map[path] = served
                for child in discovered or ():
                    if child not in asset_map and child not in paths:
                        new_assets.add(child)
        return new_assets

    pending_assets = set(asset_candidates)
    while pending_assets:
        log(f"Downloading {len(pending_assets)} assets")
        pending_assets = download_assets(pending_assets)

    # Documentation pages load a few pinned browser libraries from CDNs.
    # Keep local copies so the snapshot works without internet access.
    log("Vendoring external CDN assets for offline pages")
    try:
        vendored_assets = vendor_external_assets(output)
    except RuntimeError as error:
        log(str(error))
        return 1

    search_script = output / "assets/vendor/offline-search.js"
    search_script.parent.mkdir(parents=True, exist_ok=True)
    search_script.write_text(OFFLINE_SEARCH_SCRIPT, encoding="utf-8")

    log("Mirroring English Pagefind search index")
    try:
        pagefind_summary = mirror_pagefind(output, args.workers)
    except RuntimeError as error:
        log(str(error))
        return 1

    log("Rewriting links for local /docs-site/ serving")
    docs_files = []
    for url in page_urls:
        path = urllib.parse.urlsplit(url).path
        served = docs_map.get(path)
        if served is None:
            continue
        rel = local_rel_for(path)
        docs_files.append((path, output / rel))

    search_dest = output / local_rel_for("/search/")
    if search_dest.exists() and "/search/" in docs_map:
        text = search_dest.read_text(encoding="utf-8", errors="replace")
        inject = '<script src="/docs-site/assets/vendor/offline-search.js"></script>'
        if inject not in text:
            text = text.replace("</body>", inject + "</body>")
            search_dest.write_text(text, encoding="utf-8")

    def rewrite_page(item):
        path, dest = item
        text = dest.read_text(encoding="utf-8", errors="replace")
        rewritten = rewrite_html(text, docs_map, asset_map, path)
        dest.write_text(rewritten, encoding="utf-8")

    with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as pool:
        list(pool.map(rewrite_page, docs_files))

    for path, served in list(asset_map.items()):
        if path.endswith(".css"):
            dest = output / path.lstrip("/")
            text = dest.read_text(encoding="utf-8", errors="replace")
            dest.write_text(rewrite_css(text, asset_map, path), encoding="utf-8")
        elif path.endswith("manifest.webmanifest"):
            dest = output / path.lstrip("/")
            text = dest.read_text(encoding="utf-8", errors="replace")
            dest.write_text(rewrite_manifest(text, asset_map), encoding="utf-8")

    summary = {
        "pages": len(docs_map),
        "assets": len(asset_map),
        "vendored": vendored_assets,
        "pagefind": pagefind_summary,
        "failedPages": sorted(failed_pages),
        "missingAssets": sorted(missing_assets),
    }
    log(json.dumps(summary, indent=2))
    if failed_pages:
        log(f"Completed with {len(failed_pages)} failed page(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
