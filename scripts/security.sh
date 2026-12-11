#!/usr/bin/env bash
# Runs the static and dependency checks on the project and writes their output to
# docs/security/, each in its own file. It fails if any tool reports a problem.
#   bash scripts/security.sh
# Needs uv, with the project synced, and osv-scanner and gitleaks on PATH. The security report
# lists the tools' versions. hevm, Echidna and Medusa are in scripts/properties.sh. Slither isn't
# run: its Vyper support, through crytic-compile 0.4.2, is for Vyper 0.3.7, and fails on 0.4.3's
# source maps.
set -uo pipefail
cd "$(dirname "$0")/.."
OUT=docs/security
mkdir -p "$OUT" || exit 1
failed=0
UV=${UV:-uv}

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

# The pinned compiler's own checks: each contract compiles, with any warning it gives kept.
run vyper "$UV" run vyper -f method_identifiers contracts/StreamingPayroll.vy contracts/MockToken.vy
# The payroll's call opcodes: two STATICCALL and two CALL, all to its token, and no other.
run calls "$UV" run python scripts/calls.py
# Known vulnerabilities in every locked dependency, the Vyper compiler and titanoboa included.
REQS=$(mktemp)
trap 'rm -f "$REQS"' EXIT
"$UV" export --frozen --no-emit-project --format requirements-txt > "$REQS" || failed=1
# Two of the Vyper compiler's advisories are ignored, as neither applies, which the security
# report explains (D-2): PYSEC-2023-142 is in Vyper 0.2.15 to 0.3.0 only, and PYSEC-2025-33 in
# calls to the ecrecover and identity precompiles, which the payroll's bytecode never makes.
run pip-audit "$UV" run pip-audit --disable-pip --requirement "$REQS" \
  --ignore-vuln PYSEC-2023-142 --ignore-vuln PYSEC-2025-33
# The same, from OSV's database, which has GitHub's advisories as well as PyPI's. osv-scanner.toml
# ignores the same two, GHSA-vgf2-gvx8-xwc3 being PYSEC-2025-33's other name.
run osv-scanner osv-scanner scan source --config osv-scanner.toml --lockfile uv.lock
# Every commit on this branch, then the files as they are now.
run gitleaks-history gitleaks git . --no-banner --redact --log-opts=HEAD
run gitleaks gitleaks dir . --no-banner --redact

if [ "$failed" != 0 ]; then
  echo "At least one tool reported a problem. See $OUT/."
  exit 1
fi
echo "Every tool passed. Their output is in $OUT/."
