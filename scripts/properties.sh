#!/usr/bin/env bash
# Runs the properties of the governance contracts' compiled bytecode, and writes each run's output to
# docs/security/, without this machine's paths, failing if anything is wrong:
#   hevm     proves the check_ properties in test/symbolic, failing on a counterexample, or on a
#            property it can't fully explore;
#   echidna  and medusa fuzz the harness in test/fuzz, failing if an assertion breaks;
#   mutants  plants bugs in copies of the contracts with scripts/mutants.sh, and fails unless each is
#            caught. It takes a long time, so it only runs when asked for.
#
#   bash scripts/properties.sh [hevm] [echidna] [medusa] [mutants]
#
# With no arguments, it runs hevm, echidna and medusa. It needs forge, hevm, bitwuzla, echidna,
# medusa, solc 0.8.34 and crytic-compile on PATH.
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p docs/security || exit 1
tools=("$@")
[ ${#tools[@]} -eq 0 ] && tools=(hevm echidna medusa)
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

for tool in "${tools[@]}"; do
  case $tool in
    hevm)
      # hevm marks a property FAIL when it finds a counterexample, or can't explore it fully. A
      # property its solver can't settle could run for hours, so hevm is stopped after 20 minutes,
      # which fails the run with the output so far. symbolic.sh execs hevm, so this stops hevm even
      # where timeout signals only its own child, as Ubuntu 26.04's does, and its solvers end with it.
      BAD='\[FAIL\]|WARNING' record hevm timeout --kill-after=30 1200 bash scripts/symbolic.sh || failed=1
      # And every property must have been proved, not only none refuted.
      expected=$(cat test/symbolic/*.sol | grep -c 'function check_')
      proved=$(grep -c '\[PASS\]' docs/security/hevm.txt)
      if [ "$proved" -ne "$expected" ]; then
        echo "hevm: $proved of $expected properties proved"
        failed=1
      fi
      ;;
    echidna)
      BAD='failed!|falsified' record echidna echidna test/fuzz/GovernanceProperties.sol \
        --contract GovernanceProperties --config echidna.yaml || failed=1
      ;;
    medusa)
      rm -rf medusa-corpus
      BAD='\[FAILED\]' record medusa medusa fuzz --config medusa.json || failed=1
      # Medusa stops at its time limit without failing, so a run must reach its limit of calls.
      if ! grep -q 'Transaction test limit reached' docs/security/medusa.txt; then
        echo "medusa: stopped before its limit of calls"
        failed=1
      fi
      ;;
    mutants)
      bash scripts/mutants.sh || failed=1
      ;;
    *)
      echo "$tool isn't hevm, echidna, medusa or mutants"
      failed=1
      ;;
  esac
done
exit "$failed"
