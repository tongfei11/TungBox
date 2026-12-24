#!/bin/sh
# Exercise the embedded helper without touching system forwarding or pf.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sed -n '/^        apply_lan_gateway() {/,/^        clean_routes() {/p' Sources/TungBox/Services/TunServiceManager.swift |
  sed '$d;s|/usr/sbin/sysctl|mock_sysctl|g;s|/sbin/pfctl|mock_pfctl|g;s/\\\\n/\\n/g' > "$work/helper"
if grep -Eq '/(usr/)?sbin/' "$work/helper"; then exit 1; fi
. "$work/helper"
LOG="$work/log"
GATEWAY_FWD_BACKUP="$work/backup"
GATEWAY_PF_TOKEN="$work/token"
GATEWAY_ANCHOR=test
has_gateway_request() { return 0; }
active_physical_interface() { echo en0; }
mock_sysctl() {
  case "$2" in
    net.inet.ip.forwarding) echo 0 ;;
    *=1) [ "$fail" != enable ] ;;
    *=0) [ "$fail" != restore ] ;;
    *) return 1 ;;
  esac
}
mock_pfctl() {
  case "$1" in
    -E) echo 'Token : 123' ;;
    -a) if [ "$3" = -f ]; then cat >/dev/null; [ "$fail" != nat ]; else [ "$fail" != flush ]; fi ;;
    -X) [ "$2" = 123 ] ;;
    *) return 1 ;;
  esac
}
for fail in nat enable; do
  if apply_lan_gateway; then exit 1; fi
  teardown_lan_gateway
  [ ! -e "$GATEWAY_FWD_BACKUP" ] && [ ! -e "$GATEWAY_PF_TOKEN" ] || exit 1
done
if grep -q 'gateway enabled' "$LOG"; then exit 1; fi
fail=none
apply_lan_gateway
fail=restore
if teardown_lan_gateway; then exit 1; fi
[ -f "$GATEWAY_FWD_BACKUP" ]
fail=flush
if teardown_lan_gateway; then exit 1; fi
[ -f "$GATEWAY_PF_TOKEN" ]
fail=none
teardown_lan_gateway
[ ! -e "$GATEWAY_PF_TOKEN" ]
echo 'PASS: gateway rollback and cleanup retry'
