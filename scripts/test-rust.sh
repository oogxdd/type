#!/bin/bash
# Run the Rust tests: build them once, then run every test binary at the same
# time. Same tests as `cargo test`, which runs the binaries one after another.
#
#   scripts/test-rust.sh                 whole workspace
#   scripts/test-rust.sh -p type-core    one crate
#
# Works offline. Set CARGO_TARGET_DIR to reuse another build directory.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root" || exit 1
[ $# = 0 ] && set -- --workspace
logs=$(mktemp -d)

if ! cargo test --offline --no-run "$@" >"$logs/build.log" 2>&1; then
  grep -E '^error' -A8 "$logs/build.log" | head -80
  echo "build failed, full log: $logs/build.log"
  exit 1
fi
grep -E '^warning: ' "$logs/build.log" | sort | uniq -c

# Cargo runs each test binary from its package folder, so do the same.
package_dir() {
  local dir name
  for dir in "$root"/crates/* "$root"/apps/gpui; do
    name=$(sed -nE 's/^name *= *"(type[-a-z]*)".*/\1/p' "$dir/Cargo.toml" | head -1)
    [ "$1" = "${name//-/_}" ] && echo "$dir" && return
  done
  # The only integration test (tests/setup.rs) belongs to the sync peer.
  echo "$root/crates/type-sync-peer"
}

pids=()
while read -r binary; do
  name=$(basename "$binary")
  dir=$(package_dir "${name%-*}")
  threads=""
  # GPUI's headless windows share one application and cannot run in parallel.
  case $name in type_gpui*) threads=--test-threads=1 ;; esac
  (
    cd "$dir" || exit 1
    CARGO_MANIFEST_DIR=$dir "$binary" $threads >"$logs/$name.log" 2>&1
    status=$?
    echo "$name: $(grep '^test result' "$logs/$name.log" || echo "exit $status")"
    exit $status
  ) &
  pids+=($!)
done < <(sed -nE 's/.*Executable .* \((.*)\)$/\1/p' "$logs/build.log")

failed=0
for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
grep -hE 'panicked|^test .*FAILED' "$logs"/*.log
echo "logs: $logs"
exit $failed
