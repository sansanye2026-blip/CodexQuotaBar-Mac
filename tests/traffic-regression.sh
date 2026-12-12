#!/bin/bash
set -euo pipefail

tests="$(cd "$(dirname "$0")" && pwd)"
source_dir="${1:-}"
if [[ -z "$source_dir" ]]; then
  for candidate in "$tests/.." "$tests/../source" "$tests/../src" "$tests/../Codex额度条源码"; do
    if [[ -f "$candidate/Traffic.swift" ]]; then
      source_dir="$candidate"
      break
    fi
  done
fi
for name in Traffic ProxyIO ProxyTraffic; do
  if [[ ! -f "$source_dir/$name.swift" ]]; then
    echo "Usage: bash tests/traffic-regression.sh [directory containing Traffic.swift]" >&2
    exit 2
  fi
done
temp_dir="$(mktemp -d "${TMPDIR:-/tmp}/quota-traffic.XXXXXXXX")"
trap 'rm -rf -- "$temp_dir"' EXIT
xcrun swiftc -swift-version 5 -O -whole-module-optimization \
  -framework AppKit -framework SystemConfiguration -framework Network \
  "$source_dir/Traffic.swift" "$source_dir/ProxyIO.swift" "$source_dir/ProxyTraffic.swift" \
  "$tests/traffic/main.swift" -o "$temp_dir/traffic-tests"
"$temp_dir/traffic-tests"
/usr/bin/time -l "$temp_dir/traffic-tests" --stress
