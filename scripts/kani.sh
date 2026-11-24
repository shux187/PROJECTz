#!/usr/bin/env bash
# Runs the Kani proofs and writes their results to docs/security/kani.txt.
#   bash scripts/kani.sh
# Needs Kani (cargo install --locked kani-verifier && cargo kani setup).
set -uo pipefail
cd "$(dirname "$0")/.."
OUT=docs/security/kani.txt
{
  echo "\$ cargo kani -Z stubbing"
  cargo kani -Z stubbing 2>&1 | grep -E '^(Checking harness|VERIFICATION:|Verification Time|Complete -|Summary:|Manual Harness Summary:|Kani Rust Verifier)' | sed 's/[[:space:]]*$//'
  echo "exit status: ${PIPESTATUS[0]}"
} > "$OUT"
cat "$OUT"
[ "$(tail -n 1 "$OUT")" = "exit status: 0" ]
