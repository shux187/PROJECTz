#!/usr/bin/env bash
# Runs each of the workflow's Go fuzz targets for a while, from its seeds, and writes a summary to
# docs/security/fuzz.txt.
#   bash scripts/fuzz.sh [seconds per target, default 60]
# A failing input is kept in workflow/testdata/fuzz/, where `go test` runs it again from then on.
set -uo pipefail
cd "$(dirname "$0")/.."
SECONDS_EACH=${1:-60}
OUT=$PWD/docs/security/fuzz.txt
# The summary is the job's record, so failing to write it fails the run.
mkdir -p "$(dirname "$OUT")" || exit 1
LOGS=$(mktemp -d)
trap 'rm -rf "$LOGS"' EXIT
failed=0
cd workflow || exit 1
{
  echo "$(go version | awk '{print $3}') fuzzing, each target for $SECONDS_EACH seconds from its seeds."
  echo
} > "$OUT" || exit 1
for target in FuzzRefundReport FuzzOnDeliveryFailed; do
  echo "== $target"
  log="$LOGS/$target.log"
  go test -run='^$' -fuzz="^$target\$" -fuzztime="${SECONDS_EACH}s" . > "$log" 2>&1
  status=$?
  {
    echo "== $target: exit status $status"
    grep -E '^fuzz: elapsed' "$log" | tail -n 1
    grep -E '^(PASS|FAIL|ok|--- FAIL)|panic:|Failing input' "$log" | sed -E 's/\t[0-9.]+s$//' | head -n 20
    echo
  } >> "$OUT" || exit 1
  [ "$status" = 0 ] || failed=1
done
cat "$OUT" || exit 1
exit "$failed"
