#!/usr/bin/env bash
# Runs every security tool on the project and writes their output to docs/security/, each in its
# own file. It fails if any tool reports a problem.
#   bash scripts/security.sh
# Needs Go, golangci-lint, gosec, govulncheck, osv-scanner and gitleaks on PATH. The security
# report lists their versions.
set -uo pipefail
cd "$(dirname "$0")/.."
OUT=docs/security
mkdir -p "$OUT"
failed=0

run() {
  local name=$1
  shift
  echo "== $name"
  {
    echo "\$ $*"
    # Without colour codes, trailing spaces, or this machine's paths.
    "$@" 2>&1 | sed -E -e 's/\x1b\[[0-9;]*m//g; s/[[:space:]]*$//' -e "s#$PWD#.#g" -e 's#/home/[^/ ]+#~#g'
    echo "exit status: ${PIPESTATUS[0]}"
  } > "$OUT/$name.txt"
  local status
  status=$(tail -n 1 "$OUT/$name.txt" | sed 's/exit status: //')
  echo "   exit status $status"
  [ "$status" = 0 ] || failed=1
}

run golangci-lint golangci-lint run ./...
run gosec gosec -quiet -tags integration ./...
run govulncheck govulncheck -tags integration ./...
# OSV-Scanner finds nothing to scan on a Windows drive mounted in WSL, so it scans a copy of the
# module files instead, which works the same on CI's Linux runner.
OSV_DIR=$(mktemp -d)
trap 'rm -rf "$OSV_DIR"' EXIT
cp go.mod go.sum "$OSV_DIR/"
run osv-scanner osv-scanner scan source --recursive "$OSV_DIR"
# Every commit on this branch, then the files as they are now.
run gitleaks-history gitleaks git . --no-banner --redact --log-opts=HEAD
run gitleaks gitleaks dir . --no-banner --redact

if [ "$failed" != 0 ]; then
  echo "At least one tool reported a problem. See $OUT/."
  exit 1
fi
echo "Every tool passed. Their output is in $OUT/."
