#!/bin/bash

# Log startup
echo "Starting CKAD VNC service at $(date)"

echo "echo 'Use Ctrl + Shift + C for copying and Ctrl + Shift + V for pasting'" >> /home/candidate/.bashrc
echo "alias kubectl='echo \"kubectl not available here. Solve this question on the specified instance\"'" >> /home/candidate/.bashrc

# Persist outbound proxy settings for desktop terminals and shells. The VNC
# session process also inherits the container env, but candidate shells started
# from the desktop need the settings in their profile.
proxy_file=/etc/ckx-proxy-env
: > "$proxy_file"
if [ -n "${HTTP_PROXY:-}${HTTPS_PROXY:-}${http_proxy:-}${https_proxy:-}" ]; then
  {
    printf 'export HTTP_PROXY=%q\n' "${HTTP_PROXY:-${http_proxy:-}}"
    printf 'export HTTPS_PROXY=%q\n' "${HTTPS_PROXY:-${https_proxy:-}}"
    printf 'export http_proxy=%q\n' "${http_proxy:-${HTTP_PROXY:-}}"
    printf 'export https_proxy=%q\n' "${https_proxy:-${HTTPS_PROXY:-}}"
    printf 'export NO_PROXY=%q\n' "${NO_PROXY:-${no_proxy:-}}"
    printf 'export no_proxy=%q\n' "${no_proxy:-${NO_PROXY:-}}"
  } > "$proxy_file"
fi
chmod 644 "$proxy_file"
mkdir -p /etc/profile.d
printf 'if [ -f /etc/ckx-proxy-env ]; then . /etc/ckx-proxy-env; fi\n' > /etc/profile.d/ckx-proxy.sh
chmod 644 /etc/profile.d/ckx-proxy.sh
# /headless/.bashrc ends with `su candidate`, so source the proxy file at the
# top; otherwise the candidate shell never sees it. Keep the append for
# /home/candidate/.bashrc as well.
profile_line='if [ -f /etc/ckx-proxy-env ]; then . /etc/ckx-proxy-env; fi'
if [ -f /headless/.bashrc ] && ! grep -q 'ckx-proxy-env' /headless/.bashrc; then
  tmp_rc=$(mktemp)
  { printf '%s\n' "$profile_line"; cat /headless/.bashrc; } > "$tmp_rc"
  cat "$tmp_rc" > /headless/.bashrc
  rm -f "$tmp_rc"
fi
if [ -f /home/candidate/.bashrc ] && ! grep -q 'ckx-proxy-env' /home/candidate/.bashrc; then
  printf '\n%s\n' "$profile_line" >> /home/candidate/.bashrc
fi

# Configure Firefox to use the container's outbound HTTP(S) proxy. The baked
# enterprise policy file is updated at boot because proxy URLs are deployment
# specific. Firefox requires host:port (no scheme); credentials, if any, are
# entered by the candidate when prompted.
configure_firefox_proxy() {
  python3 - <<'PY' || true
import json
import os
import sys
import urllib.parse

def parse_proxy(value):
    value = (value or "").strip()
    if not value:
        return None
    if "://" not in value:
        value = "http://" + value
    parts = urllib.parse.urlsplit(value)
    if not parts.hostname:
        return None
    host = parts.hostname
    if ":" in host and not host.startswith("["):
        host = "[%s]" % host
    port = parts.port or (443 if parts.scheme == "https" else 80)
    return "%s:%d" % (host, port)

http_proxy = parse_proxy(os.environ.get("HTTP_PROXY") or os.environ.get("http_proxy"))
https_proxy = parse_proxy(os.environ.get("HTTPS_PROXY") or os.environ.get("https_proxy"))
offline_docs = (os.environ.get("CKX_OFFLINE") or "").strip().lower() == "true"
if not http_proxy and not https_proxy and not offline_docs:
    sys.exit(0)
if http_proxy and not https_proxy:
    https_proxy = http_proxy
if https_proxy and not http_proxy:
    http_proxy = https_proxy

policy_path = "/etc/firefox/policies/policies.json"
try:
    with open(policy_path, "r", encoding="utf-8") as fh:
        data = json.load(fh)
except (OSError, ValueError):
    data = {"policies": {}}
policies = data.setdefault("policies", {})

if http_proxy and https_proxy:
    proxy = policies.setdefault("Proxy", {})
    proxy["Mode"] = "manual"
    proxy["HTTPProxy"] = http_proxy
    if http_proxy == https_proxy:
        proxy["UseHTTPProxyForAllProtocols"] = True
        proxy.pop("SSLProxy", None)
    else:
        proxy["UseHTTPProxyForAllProtocols"] = False
        proxy["SSLProxy"] = https_proxy

    no_proxy = os.environ.get("NO_PROXY") or os.environ.get("no_proxy") or os.environ.get("CKX_NO_PROXY") or ""
    bypass = [part.strip() for part in no_proxy.split(",") if part.strip()]
    if bypass:
        proxy["Passthrough"] = ", ".join(bypass)

if offline_docs:
    docs_url = (os.environ.get("CKX_DOCS_URL") or "").strip() or "http://nginx/docs-site/docs/home/"
    if docs_url.startswith("/"):
        docs_url = "http://nginx" + docs_url
    online_docs_url = (os.environ.get("CKX_ONLINE_DOCS_URL") or "").strip() or "https://kubernetes.io/docs/home/"
    policies["Homepage"] = {
        "URL": docs_url,
        "StartPage": "homepage",
        "Locked": False,
    }
    policies["DisplayBookmarksToolbar"] = "always"
    bookmarks = policies.get("Bookmarks")
    if not isinstance(bookmarks, list):
        bookmarks = []
    managed_titles = {
        "Kubernetes Documentation (Offline)",
        "Kubernetes Documentation (Online)",
    }
    bookmarks = [
        item for item in bookmarks
        if not (isinstance(item, dict) and item.get("Title") in managed_titles)
    ]
    bookmarks.append({
        "Title": "Kubernetes Documentation (Offline)",
        "URL": docs_url,
        "Placement": "toolbar",
    })
    if online_docs_url and online_docs_url != docs_url:
        bookmarks.append({
            "Title": "Kubernetes Documentation (Online)",
            "URL": online_docs_url,
            "Placement": "toolbar",
        })
    policies["Bookmarks"] = bookmarks

with open(policy_path, "w", encoding="utf-8") as fh:
    json.dump(data, fh, indent=2)
    fh.write("\n")
PY
}

configure_firefox_proxy

# Run in the background - don't block the main container startup
python3 /tmp/agent.py &

exit 0 