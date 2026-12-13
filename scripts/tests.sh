#!/usr/bin/env bash
# Runs the contracts' tests and the workflow's, and keeps what they print in docs/security/:
#   forge-test.txt  every Foundry test, with its logs, the gas the tests measure among them;
#   go-test.txt     the workflow's tests with the race detector, and its coverage, function by
#                   function.
#   bash scripts/tests.sh
# It fails if any test does. Needs forge and Go on PATH.
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p docs/security || exit 1
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
failed=0

# clean: strips colour codes, this checkout's path and home directories from a tool's output.
clean() {
  sed -E -e 's/\x1b\[[0-9;]*m//g' -e "s#$PWD/##g" -e 's#/home/[^/ ]+#~#g'
}

echo "== forge test"
forge test -vv > "$WORK/forge.log" 2>&1 || failed=1
clean < "$WORK/forge.log" > docs/security/forge-test.txt || exit 1
grep -E "^Ran [0-9]+ test suites|^ +(gas for|least gas)" docs/security/forge-test.txt || true

echo "== go test"
(cd workflow && go test -race -count=1 -covermode=atomic -coverprofile="$WORK/coverage.out" -v ./...) \
  > "$WORK/go.log" 2>&1 || failed=1
{
  echo "$(cd workflow && go version)"
  echo
  cat "$WORK/go.log"
  echo
  if [ -f "$WORK/coverage.out" ]; then
    (cd workflow && go tool cover -func="$WORK/coverage.out")
  fi
} | clean > docs/security/go-test.txt || exit 1
grep -E "^(ok|FAIL|total:)" docs/security/go-test.txt || true
exit "$failed"
