#!/usr/bin/env bash
# Runs the static and dependency checks and writes their output to docs/security/, each in its own
# file. It fails if any tool reports a problem.
#   bash scripts/security.sh
# Needs cargo with Clippy, cargo-deny, cargo-audit, osv-scanner and gitleaks on PATH. The security
# report lists their versions. Fuzzing and Kani have their own scripts, fuzz.sh and kani.sh.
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

run clippy cargo clippy --all-targets --locked -- -D warnings
run cargo-deny cargo deny --all-features check
run cargo-audit cargo audit --deny warnings
# OSV-Scanner finds nothing to scan on a Windows drive mounted in WSL, so it scans a copy of the
# lock files instead, which works the same on CI's Linux runner. They are the crate's, the fuzz
# targets', and the two test-data generators'.
OSV_DIR=$(mktemp -d)
trap 'rm -rf "$OSV_DIR"' EXIT
mkdir -p "$OSV_DIR/fuzz" "$OSV_DIR/scripts/ct-vectors" "$OSV_DIR/scripts/oz-vectors"
cp Cargo.lock "$OSV_DIR/"
cp fuzz/Cargo.lock "$OSV_DIR/fuzz/"
cp scripts/ct-vectors/go.mod scripts/ct-vectors/go.sum "$OSV_DIR/scripts/ct-vectors/"
cp scripts/oz-vectors/package.json scripts/oz-vectors/package-lock.json "$OSV_DIR/scripts/oz-vectors/"
run osv-scanner osv-scanner scan source --recursive "$OSV_DIR"
run gitleaks gitleaks dir . --no-banner --redact

if [ "$failed" != 0 ]; then
  echo "At least one tool reported a problem. See $OUT/."
  exit 1
fi
echo "Every tool passed. Their output is in $OUT/."
