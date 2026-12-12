#!/usr/bin/env bash
# Plants bugs in copies of the escrow, one at a time, and runs the tests, hevm, Echidna and Medusa
# against each, writing what each did to docs/security/mutants.txt. It shows the checks aren't
# vacuous: a check that passes whatever the contract does proves nothing.
#   bash scripts/mutants.sh [mutant...]
# Needs what scripts/properties.sh needs. It works in a scratch copy, so the project's own files are
# never touched, even if it's stopped halfway. It fails unless every bug is caught by the tests and
# by at least one of hevm, Echidna and Medusa.
#
# How each tool's result is read:
# - forge test: the tests that fail;
# - hevm: each property is run on its own, so one hevm can't finish on a bug doesn't hide what the
#   others find. A property catches the bug only with a counterexample hevm replays to confirm. One
#   stopped at its time limit, or whose counterexamples don't replay, is shown as inconclusive;
# - Echidna and Medusa: the harness's functions whose assertions break.
#
# Each check has a time limit, past which it's stopped with everything it started. The script stops
# them itself, as Ubuntu 26.04's timeout stops only its own child, and nothing leaves the script's
# process group, so whatever stops the script can stop them all.
set -uo pipefail
cd "$(dirname "$0")/.."
OUT=$PWD/docs/security/mutants.txt
mkdir -p docs/security
# The limits, in seconds: the tests, each hevm property, Echidna and Medusa.
TEST_LIMIT=900
HEVM_LIMIT=300
ECHIDNA_LIMIT=900
MEDUSA_LIMIT=600
mapfile -t PROPERTIES < <(grep -ohE 'function check_[A-Za-z0-9_]+' test/symbolic/*.sol | cut -d' ' -f2)
if [ ${#PROPERTIES[@]} -eq 0 ]; then
  echo "No check_ properties in test/symbolic" >&2
  exit 1
fi

# kill_tree PID: stops a process and everything it started. Each is paused first, so it can't start
# more while its children are found.
kill_tree() {
  local child
  kill -STOP "$1" 2> /dev/null
  for child in $(pgrep -P "$1"); do
    kill_tree "$child"
  done
  kill -KILL "$1" 2> /dev/null
}

# limited SECONDS FILE COMMAND...: runs the command with its output in FILE. Past SECONDS, it stops
# the command and everything it started, and returns 124.
step=""
limited() {
  local limit=$1 out=$2 started=$SECONDS status
  shift 2
  "$@" > "$out" 2>&1 < /dev/null &
  step=$!
  while kill -0 "$step" 2> /dev/null; do
    if [ $((SECONDS - started)) -ge "$limit" ]; then
      kill_tree "$step"
      wait "$step" 2> /dev/null
      step=""
      return 124
    fi
    sleep 1
  done
  wait "$step"
  status=$?
  step=""
  return "$status"
}

# plain FILE: the file without colour codes.
plain() {
  sed -E 's/\x1b\[[0-9;]*m//g' "$1"
}

# join SEPARATOR WORD...: the words, with the separator between each.
join() {
  local separator=$1 result=$2 word
  shift 2
  for word in "$@"; do
    result+="$separator$word"
  done
  printf '%s\n' "$result"
}

# The names of the failing tests in forge's output, on stdin. Each test's result starts a line with
# [PASS] or [FAIL...]. Its name comes before its figures, "(gas: ...)" or "(runs: ...)", on the same
# line for a unit or fuzz test, whose counterexample may hold brackets, and after the sequence of
# calls for a contract's only invariant. Where a contract has several, each ends its own line.
forge_verdict() {
  python3 -c '
import re, sys
text = sys.stdin.read()
failed, passed = set(), 0
for block in re.split(r"(?m)^(?=\[(?:PASS|FAIL))", text):
    name = re.search(r"(\w+)\([^()]*\) \((?:gas|runs):", block) or re.match(r"[^\n]*\] (\w+)[ \t]*(?:\n|$)", block)
    if not name:
        continue
    if block.startswith("[FAIL"):
        failed.add(name.group(1))
    elif block.startswith("[PASS"):
        passed += 1
if failed:
    print("caught, by " + ", ".join(sorted(failed)))
elif passed:
    print(f"missed (all {passed} tests pass)")
else:
    print("no result")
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

WORK=$(mktemp -d)
trap '[ -n "$step" ] && kill_tree "$step"; rm -rf "$WORK"' EXIT
trap 'exit 143' TERM INT
cp -r src test script testdata foundry.toml echidna.yaml medusa.json "$WORK/"
mkdir -p "$WORK/lib" "$WORK/scripts"
ln -s "$PWD/lib/forge-std" "$WORK/lib/forge-std"
cp scripts/symbolic.sh "$WORK/scripts/"
cd "$WORK" || exit 1
SRC=src/AutoRefund.sol
cp "$SRC" AutoRefund.sol.original
failed=0

# name|what the bug does|the sed edit that plants it
MUTANTS=(
  'forwarder|Anyone, not only the forwarder, can deliver a report.|s/if (msg.sender != forwarder) revert NotForwarder(msg.sender);//'
  'workflow|A report from any workflow is taken.|s/if (owner != workflowOwner || name != workflowName) revert WrongWorkflow(owner, name);//'
  'owner|Only the workflow'"'"'s name is checked, not its owner, though names can collide.|s/if (owner != workflowOwner || name != workflowName)/if (name != workflowName)/'
  'shipment|A report'"'"'s shipment isn'"'"'t checked against its payment'"'"'s.|s/if (shipment == bytes32(0) || shipment != payment.shipment) revert WrongShipment(id, shipment);//'
  'failure|A refund doesn'"'"'t need the carrier'"'"'s record that delivery failed.|/function _refund(/,/_payOut/ s/if (tracker.statusOf(payment.shipment) != IDeliveryTracker.Status.Failed) revert NotFailed(id);//'
  'twice|A refund doesn'"'"'t check that the payment is still open.|/function _refund(/,/_payOut/ s/if (payment.state != State.Open) revert NotOpen(id);//'
  'release|The payee can take a payment without the carrier'"'"'s record of its delivery.|s/if (tracker.statusOf(payment.shipment) != IDeliveryTracker.Status.Delivered) revert NotDelivered(id);//'
  'confirm|Anyone, not only the payer, can confirm a delivery.|/function confirmDelivery(/,/_release/ s/if (msg.sender != payment.payer) revert NotPayer(id, msg.sender);//'
  'kept|A payout that can'"'"'t be pushed is lost, not kept for its owner.|s/owed\[account\] += amount;//'
  'withdraw|A withdrawal leaves what it paid owed, so it can be taken again.|/function withdraw()/,/emit Withdrawn/ s/owed\[msg.sender\] = 0;//'
)
wanted=("$@")

{
  echo "Bugs planted in copies of src/AutoRefund.sol by scripts/mutants.sh, one at a time, and what"
  echo "each check did with each. A check catches a bug when it fails: a test or an assertion breaks,"
  echo "or hevm finds a counterexample it replays to confirm. hevm runs each property on its own, for"
  echo "up to $HEVM_LIMIT s."
  echo
} > report.txt

for entry in "${MUTANTS[@]}"; do
  IFS='|' read -r name what edit <<< "$entry"
  if [ ${#wanted[@]} -gt 0 ] && [[ ! " ${wanted[*]} " =~ " $name " ]]; then
    continue
  fi
  cp AutoRefund.sol.original "$SRC"
  sed -i "$edit" "$SRC"
  if cmp -s AutoRefund.sol.original "$SRC"; then
    echo "$name: the edit didn't apply" >&2
    exit 1
  fi
  echo "== $name: $what"
  started=$SECONDS
  rm -rf out cache crytic-export medusa-corpus

  limited "$TEST_LIMIT" forge.txt forge test
  status=$?
  tests=$(plain forge.txt | forge_verdict)
  [ "$status" -eq 124 ] && tests+=" (stopped after $TEST_LIMIT s)"

  caught=()
  unsure=()
  held=0
  for property in "${PROPERTIES[@]}"; do
    limited "$HEVM_LIMIT" hevm.txt bash scripts/symbolic.sh --match "$property"
    status=$?
    plain hevm.txt > hevm-plain.txt
    if [ "$status" -eq 124 ]; then
      unsure+=("$property (stopped after $HEVM_LIMIT s)")
    elif [ "$(grep -c '\[RUNNING\]' hevm-plain.txt)" -ne 1 ]; then
      unsure+=("$property (hevm ran $(grep -c '\[RUNNING\]' hevm-plain.txt) properties)")
    elif grep -q '\[PASS\]' hevm-plain.txt; then
      held=$((held + 1))
    elif grep -q '\[validated\]' hevm-plain.txt; then
      caught+=("$property")
    else
      unsure+=("$property (no counterexample replayed)")
    fi
  done
  hevm=""
  [ ${#caught[@]} -gt 0 ] && hevm="caught, by $(join ', ' "${caught[@]}")"
  if [ ${#unsure[@]} -gt 0 ]; then
    [ -n "$hevm" ] && hevm+="; "
    hevm+="inconclusive for $(join ', ' "${unsure[@]}")"
  fi
  [ -z "$hevm" ] && hevm="missed (all $held properties hold)"

  limited "$ECHIDNA_LIMIT" echidna.txt echidna test/fuzz/RefundProperties.sol --contract RefundProperties \
    --config echidna.yaml --format text
  status=$?
  echidna=$(plain echidna.txt | fuzz_verdict)
  [ "$status" -eq 124 ] && echidna+=" (stopped after $ECHIDNA_LIMIT s)"

  limited "$MEDUSA_LIMIT" medusa.txt medusa fuzz --config medusa.json
  status=$?
  medusa=$(plain medusa.txt | fuzz_verdict)
  [ "$status" -eq 124 ] && medusa+=" (stopped after $MEDUSA_LIMIT s)"

  took=$((SECONDS - started))
  {
    echo "$name: $what"
    echo "  forge test: $tests"
    echo "  hevm:       $hevm"
    echo "  Echidna:    $echidna"
    echo "  Medusa:     $medusa"
    echo "  took $took s"
    echo
  } | tee -a report.txt
  if [[ $tests != caught* ]] || { [[ $hevm != caught* ]] && [[ $echidna != caught* ]] && [[ $medusa != caught* ]]; }; then
    failed=1
  fi
done

cp report.txt "$OUT"
exit "$failed"
