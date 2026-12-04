#!/usr/bin/env bash
# Plants bugs in copies of the raffle, one at a time, and runs the tests, hevm, Echidna and Medusa
# against each, writing what each did to docs/security/mutants.txt. It shows the checks aren't
# vacuous: a check that passes whatever the contract does proves nothing.
#   bash scripts/mutants.sh [mutant...]
# Needs what scripts/properties.sh needs. It works in a scratch copy, so the project's own files are
# never touched, even if it's stopped halfway. It fails unless every bug is caught by the tests and
# by at least one of hevm, Echidna and Medusa.
#
# How each tool's result is read:
# - forge test: the tests that fail, leaving out the statistical tests, which take minutes and test
#   nothing these bugs change;
# - hevm: a property catches the bug only with a counterexample hevm replays to confirm. A property
#   it can't finish, or whose counterexample doesn't replay, is shown as inconclusive;
# - Echidna and Medusa: the harness's functions whose assertions break.
set -uo pipefail
cd "$(dirname "$0")/.."
OUT=docs/security/mutants.txt
mkdir -p docs/security
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cp -r src test script foundry.toml echidna.yaml medusa.json "$WORK/"
mkdir -p "$WORK/lib"
ln -s "$PWD/lib/forge-std" "$WORK/lib/forge-std"
mkdir -p "$WORK/scripts"
cp scripts/symbolic.sh "$WORK/scripts/"
SRC="$WORK/src/FairRaffle.sol"
cp "$SRC" "$WORK/FairRaffle.sol.original"
failed=0

# name|what the bug does|the sed edit that plants it
MUTANTS=(
  'forged|Anyone, not only the coordinator, can answer a request.|s/if (msg.sender != address(COORDINATOR)) revert/if (msg.sender == address(0)) revert/'
  'second|The draw can ask VRF again while it waits for an answer.|/function draw()/,/TooEarly/ s/if (status != Status.Open) revert NotOpen();//'
  'winner|The ticket at the end of each purchase goes to that purchase rather than the next.|s/if (list\[mid\].end > ticket)/if (list[mid].end >= ticket)/'
  'refund|A refund leaves what was paid owed, so it can be taken again.|/function refund(/,/_pay/ s/paid\[cancelledRound\]\[msg.sender\] = 0;//'
  'timeout|A draw can be cancelled as soon as it has been requested.|s/uint256 due = requestedAt + FULFIL_TIMEOUT;/uint256 due = requestedAt;/'
  'tail|The biased tail is one word too short, so its first word is kept.|s/uint256 remainder = (type(uint256).max % tickets + 1) % tickets;/uint256 remainder = type(uint256).max % tickets;/'
)
wanted=("$@")

# The names of the failing tests in forge's output, on stdin.
forge_verdict() {
  python3 -c '
import re, sys
text = sys.stdin.read()
failed = sorted(set(re.findall(r"\[FAIL[^\]]*\] (\w+)\(", text)))
passed = len(re.findall(r"\[PASS\]", text))
if failed:
    print("caught, by " + ", ".join(failed))
elif passed:
    print(f"missed (all {passed} tests pass)")
else:
    print("no result")
'
}

# Which of hevm's properties caught the bug, from its output on stdin.
hevm_verdict() {
  python3 -c '
import re, sys
caught, unsure, passed = [], [], 0
for block in re.split(r"\[RUNNING\] ", sys.stdin.read())[1:]:
    name = block.split("(")[0].strip()
    if "[PASS]" in block:
        passed += 1
    elif "Counterexample" in block and "not reproducible" not in block:
        caught.append(name)
    else:
        unsure.append(name)
parts = []
if caught:
    parts.append("caught, by " + ", ".join(caught))
if unsure:
    parts.append("inconclusive for " + ", ".join(unsure))
if not caught and not unsure:
    parts.append(f"missed (all {passed} properties hold)" if passed else "no result")
print("; ".join(parts))
'
}

# The harness functions whose assertions broke, from a fuzzer's output on stdin.
fuzz_verdict() {
  python3 -c '
import re, sys
text = sys.stdin.read()
names = set(re.findall(r"^(\w+)\(.*\): failed", text, re.M))
names |= set(re.findall(r"\[FAILED\] Assertion Test: \w+\.(\w+)\(", text))
if names:
    print("caught, by " + ", ".join(sorted(names)))
elif "passing" in text or "[PASSED]" in text:
    print("missed")
else:
    print("no result")
'
}

{
  echo "Bugs planted in copies of src/FairRaffle.sol by scripts/mutants.sh, one at a time, and what"
  echo "each check did with each. A check catches a bug when it fails: a test or an assertion breaks,"
  echo "or hevm finds a counterexample it replays to confirm."
  echo
} > "$WORK/report.txt"

for entry in "${MUTANTS[@]}"; do
  IFS='|' read -r name what edit <<< "$entry"
  if [ ${#wanted[@]} -gt 0 ] && [[ ! " ${wanted[*]} " =~ " $name " ]]; then
    continue
  fi
  cp "$WORK/FairRaffle.sol.original" "$SRC"
  sed -i "$edit" "$SRC"
  if cmp -s "$WORK/FairRaffle.sol.original" "$SRC"; then
    echo "$name: the edit didn't apply" >&2
    exit 1
  fi
  echo "== $name: $what"
  started=$SECONDS
  rm -rf "$WORK/out" "$WORK/cache" "$WORK/crytic-export" "$WORK/medusa-corpus"
  tests=$(cd "$WORK" && forge test --no-match-contract Statistics 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g' | forge_verdict)
  hevm=$(cd "$WORK" && timeout -s KILL 2400 bash scripts/symbolic.sh 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g' | hevm_verdict)
  echidna=$(cd "$WORK" && timeout -s KILL 900 echidna test/fuzz/RaffleProperties.sol --contract RaffleProperties \
    --config echidna.yaml --format text 2>&1 | fuzz_verdict)
  medusa=$(cd "$WORK" && timeout -s KILL 600 medusa fuzz --config medusa.json 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g' | fuzz_verdict)
  took=$((SECONDS - started))
  {
    echo "$name: $what"
    echo "  forge test: $tests"
    echo "  hevm:       $hevm"
    echo "  Echidna:    $echidna"
    echo "  Medusa:     $medusa"
    echo "  took $took s"
    echo
  } | tee -a "$WORK/report.txt"
  if [[ $tests != caught* ]] || { [[ $hevm != caught* ]] && [[ $echidna != caught* ]] && [[ $medusa != caught* ]]; }; then
    failed=1
  fi
done

cp "$WORK/report.txt" "$OUT"
exit "$failed"
