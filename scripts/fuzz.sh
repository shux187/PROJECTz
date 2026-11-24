#!/usr/bin/env bash
# Runs each cargo-fuzz target for a while and writes a summary to docs/security/fuzz.txt.
#   bash scripts/fuzz.sh [seconds per target, default 300]
# Needs a nightly toolchain and cargo-fuzz. The corpus is kept in a temporary directory, so the
# thousands of small files libFuzzer writes stay out of the repository.
set -uo pipefail
cd "$(dirname "$0")/.."
SECONDS_EACH=${1:-300}
OUT=docs/security/fuzz.txt
CORPUS=$(mktemp -d)
trap 'rm -rf "$CORPUS"' EXIT
failed=0
{
  echo "cargo-fuzz $(cargo fuzz --version 2>/dev/null | awk '{print $2}'), $(rustc +nightly --version)"
  echo "Each target ran for $SECONDS_EACH seconds, from an empty corpus."
  echo
} > "$OUT"
for target in parse_values trees verifiers; do
  echo "== $target"
  mkdir -p "$CORPUS/$target"
  log="$CORPUS/$target.log"
  cargo +nightly fuzz run "$target" "$CORPUS/$target" -- \
    -max_total_time="$SECONDS_EACH" -print_final_stats=1 > "$log" 2>&1
  status=$?
  {
    echo "== $target: exit status $status"
    grep -E '^Done [0-9]+ runs|stat::number_of_executed_units|stat::peak_rss_mb|cov: [0-9]+' "$log" | tail -n 4
    grep -E 'ERROR|panicked|deadly signal|SUMMARY' "$log" | head -n 20
    echo
  } >> "$OUT"
  [ "$status" = 0 ] || failed=1
done
cat "$OUT"
exit "$failed"
