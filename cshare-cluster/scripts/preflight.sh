#!/bin/bash
# Preflight for cshare-cluster: locate the CLI, probe the LAN cluster, report the host pool.
# Exit 0 when a usable master with at least one online node is reachable; exit 2 otherwise.
# Output is key=value lines for easy parsing by an agent.

set -u

find_cli() {
  if [ -n "${CSHARE_BIN:-}" ] && [ -x "${CSHARE_BIN}" ]; then
    printf '%s\n' "$CSHARE_BIN"; return 0
  fi
  local cand
  for cand in \
    "$(command -v cshare 2>/dev/null || true)" \
    "$HOME/.local/bin/cshare" \
    "$HOME/Applications/cshare-topbar.app/Contents/Resources/cshare" \
    "$HOME/Applications/cshare.app/Contents/MacOS/cshare" \
    "/Applications/cshare-topbar.app/Contents/Resources/cshare" \
    "/Applications/cshare.app/Contents/MacOS/cshare"; do
    if [ -n "$cand" ] && [ -x "$cand" ]; then
      printf '%s\n' "$cand"; return 0
    fi
  done
  return 1
}

host_pool() {
  local os arch
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  arch="$(uname -m)"
  case "$arch" in
    x86_64|amd64) arch="amd64" ;;
    arm64|aarch64) arch="arm64" ;;
  esac
  printf '%s-%s\n' "$os" "$arch"
}

POOL="$(host_pool)"
echo "HOST_POOL=$POOL"

CLI="$(find_cli || true)"
if [ -z "$CLI" ]; then
  echo "CLI_FOUND=0"
  echo "CLUSTER_OK=0"
  echo "REASON=cshare CLI not found (looked in PATH, ~/.local/bin, app bundles)"
  exit 2
fi
echo "CLI_FOUND=1"
echo "CLI=$CLI"
echo "CLI_VERSION=$("$CLI" version 2>/dev/null | head -1 | awk '{print $2}')"

STATUS_JSON="$("$CLI" status --json 2>/dev/null)" || STATUS_JSON=""
if [ -z "$STATUS_JSON" ]; then
  echo "CLUSTER_OK=0"
  echo "REASON=cshare status failed (no master discovered on UDP 7978 / http://127.0.0.1:7979)"
  exit 2
fi

if command -v python3 >/dev/null 2>&1; then
  SUMMARY="$(printf '%s' "$STATUS_JSON" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    print("REASON=invalid state json"); sys.exit(0)
nodes = d.get("nodes") or []
st = d.get("stats") or {}
now = int(d.get("now") or 0)
# NodeOnlineWindowMS in the master is 30s; only count nodes with a recent heartbeat.
online_window = 30000
pools = {}
online = 0
for n in nodes:
    last = int(n.get("last_seen") or 0)
    if not last or not n.get("pool"):
        continue
    if now and now - last > online_window:
        continue
    online += 1
    pools[n["pool"]] = pools.get(n["pool"], 0) + int(n.get("slots") or 0)
print("VERSION=" + str(d.get("version", "")))
print("ONLINE_NODES=" + str(st.get("online_nodes", online)))
print("TOTAL_SLOTS=" + str(st.get("total_slots", 0)))
print("RUNNING=" + str(st.get("running", 0)))
print("PENDING=" + str(st.get("pending", 0)))
for p in sorted(pools):
    print("POOL_" + p.replace("-", "_") + "=" + str(pools[p]))
host = d.get("local") or {}
print("LOCAL_NODE=" + str(host.get("node_name", "")))
print("LOCAL_POOL=" + str(host.get("pool", "")))
print("LOCAL_ENABLED_SLOTS=" + str(host.get("enabled_slots", "")))
print("LOCAL_EDITABLE=" + ("1" if host.get("editable") else "0"))
')"
  printf '%s\n' "$SUMMARY"
  ONLINE="$(printf '%s\n' "$SUMMARY" | sed -n 's/^ONLINE_NODES=//p')"
  if [ -n "$ONLINE" ] && [ "$ONLINE" -gt 0 ] 2>/dev/null; then
    echo "CLUSTER_OK=1"
    exit 0
  fi
  echo "CLUSTER_OK=0"
  echo "REASON=master reachable but no online worker nodes"
  exit 2
fi

# Fallback without python3: just report reachability.
echo "CLUSTER_OK=1"
echo "REASON=python3 missing; raw status json follows"
printf '%s\n' "$STATUS_JSON" | head -c 2000
exit 0
