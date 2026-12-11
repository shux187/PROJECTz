#!/usr/bin/env bash
# Runs the Solidity harness in harness/ against the payroll's compiled bytecode, and writes each
# run's output to docs/security/, without this machine's paths, failing if anything is wrong:
#   hevm     proves PayrollProofs' check_ properties, failing on a counterexample, or a property
#            it can't fully explore. Its unproven_ ones, which hevm can't settle, aren't run, as
#            docs/security-report.md explains;
#   echidna  and medusa run PayrollFuzz's stateful properties, failing if an assertion breaks;
#   reach    runs Echidna on the canary in PayrollReach.sol, failing unless the stateful run
#            reaches all eleven states it names.
#
#   bash scripts/properties.sh [hevm] [echidna] [medusa] [reach]
#
# With no arguments, it runs them all. It needs forge, hevm, bitwuzla, echidna, medusa, solc 0.8.34
# and crytic-compile on PATH, and harness/PayrollCode.sol up to date
# (uv run python scripts/harness.py --check).
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p docs/security || exit 1
tools=("$@")
[ ${#tools[@]} -eq 0 ] && tools=(hevm echidna medusa reach)
export FOUNDRY_CONFIG=foundry.symbolic.toml
failed=0

# clean: strips colour codes, this checkout's path and home directories from a tool's output.
clean() {
  sed -E -e "s#$PWD/##g" -e 's/\x1b\[[0-9;]*m//g' -e 's#/home/[^/ ]+#~#g'
}

# record NAME COMMAND...: runs the command, keeps its output in docs/security/NAME.txt with how
# long it took, and succeeds only if it did and the output has none of the words given in BAD.
record() {
  local name=$1 out started
  shift
  out="docs/security/$name.txt"
  echo "== $name"
  started=$SECONDS
  {
    echo "\$ $*"
    "$@" 2>&1
    local status=$?
    echo "took $((SECONDS - started)) s"
    echo "exit status: $status"
  } | clean > "$out" || return 1
  tail -n 25 "$out"
  [ "$(tail -n 1 "$out")" = "exit status: 0" ] || return 1
  if [ -n "${BAD:-}" ] && grep -Eq "$BAD" "$out"; then
    echo "$name: the output has $BAD"
    return 1
  fi
}

HEVM_ARGS=(--root . --prefix check --solver bitwuzla --num-solvers 2 --smt-timeout 300 --max-iterations 64)

for tool in "${tools[@]}"; do
  case $tool in
    hevm)
      forge build --ast > /dev/null || { failed=1; continue; }
      # hevm marks a property FAIL when it finds a counterexample, or can't explore it fully. Its
      # iteration limit is for loops, and the only one is the payroll's over a batch, of three.
      BAD='\[FAIL\]|WARNING' record hevm hevm test "${HEVM_ARGS[@]}" || failed=1
      ;;
    echidna)
      BAD='failed!|falsified' record echidna echidna harness/PayrollFuzz.sol \
        --contract PayrollFuzz --config echidna.yaml || failed=1
      ;;
    medusa)
      BAD='\[FAILED\]' record medusa medusa fuzz --config medusa.json || failed=1
      ;;
    reach)
      # Every assertion in the canary must break, so Echidna exits with a failure, by design.
      echo "== reach"
      out=docs/security/reach.txt
      started=$SECONDS
      {
        echo "\$ echidna harness/PayrollReach.sol --contract PayrollReach --config echidna-reach.yaml"
        echidna harness/PayrollReach.sol --contract PayrollReach --config echidna-reach.yaml 2>&1
        echo "took $((SECONDS - started)) s"
      } | clean > "$out"
      reached=$(grep -cE '^reach_[0-9]+_[A-Za-z]+\(\): failed' "$out")
      echo "States the stateful run reached: $reached of 11" | tee -a "$out"
      [ "$reached" = 11 ] || failed=1
      ;;
    *)
      echo "$tool isn't hevm, echidna, medusa or reach"
      failed=1
      ;;
  esac
done
exit "$failed"
