#!/usr/bin/env bash
# Measures the tests' coverage of the contracts in src/, writes Foundry's summary to
# docs/security/coverage.txt, and fails if they cover less than 95% of FairRaffle.sol's lines.
#   bash scripts/coverage.sh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p docs/security
forge coverage --report summary --no-match-coverage '(test|script|lib)/' 2>&1 \
  | sed -E 's/\x1b\[[0-9;]*m//g' > docs/security/coverage.txt
cat docs/security/coverage.txt
python3 - docs/security/coverage.txt <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
row = re.search(r"^\|\s*src/FairRaffle\.sol\s*\|\s*([\d.]+)%", text, re.M)
if not row:
    sys.exit("No coverage row for src/FairRaffle.sol.")
lines = float(row.group(1))
print(f"FairRaffle.sol: {lines}% of its lines")
if lines < 95:
    sys.exit("Under 95% of FairRaffle.sol's lines are covered.")
PY
