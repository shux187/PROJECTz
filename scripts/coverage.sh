#!/usr/bin/env bash
# Measures the tests' coverage of the contracts in src/, writes Foundry's summary to
# docs/security/coverage.txt, and fails if they cover less than 95% of the lines of the sender or
# the receiver. CCIP's vendored interfaces hold no code to cover.
#   bash scripts/coverage.sh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p docs/security
forge coverage --report summary --no-match-coverage '(test|script|lib|src/vendor)/' 2>&1 \
  | sed -E 's/\x1b\[[0-9;]*m//g' > docs/security/coverage.txt
cat docs/security/coverage.txt
python3 - docs/security/coverage.txt <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
short = []
for contract in ("GovernanceSender.sol", "GovernanceReceiver.sol"):
    row = re.search(rf"^\|\s*src/{re.escape(contract)}\s*\|\s*([\d.]+)%", text, re.M)
    if not row:
        sys.exit(f"No coverage row for src/{contract}.")
    lines = float(row.group(1))
    print(f"{contract}: {lines}% of its lines")
    if lines < 95:
        short.append(contract)
if short:
    sys.exit("Under 95% of the lines are covered in " + ", ".join(short) + ".")
PY
