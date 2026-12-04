#!/usr/bin/env bash
# Runs the Solidity harness in harness/ against the guard's compiled bytecode, and writes each run's
# output to docs/security/, without this machine's paths, failing if anything is wrong:
#   hevm     proves GuardProperties' check_ property, failing on a counterexample, or a property
#            it can't fully explore;
#   echidna  and medusa fuzz its properties, failing if an assertion breaks;
#   reach    runs Echidna on the canary in GuardReach.sol, failing unless the fuzz inputs reach
#            every one of the guard's eleven verdicts;
#   mutants  plants five bugs in copies of the guard, with scripts/mutants.py, and fails unless
#            hevm finds each one. It takes about 40 minutes, so it only runs when asked for.
#
#   bash scripts/properties.sh [hevm] [echidna] [medusa] [reach] [mutants]
#
# With no arguments, it runs hevm, echidna, medusa and reach. It needs forge, hevm, bitwuzla,
# echidna, medusa, solc 0.8.34, crytic-compile and uv on PATH, and harness/GuardCode.sol up to
# date (uv run python scripts/harness.py --check).
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p docs/security || exit 1
tools=("$@")
[ ${#tools[@]} -eq 0 ] && tools=(hevm echidna medusa reach)
export FOUNDRY_CONFIG=foundry.symbolic.toml
UV=${UV:-uv}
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
      # iteration limit is for loops, and there are none but the harness's 19 cases of decimals,
      # so it's set well above them.
      BAD='\[FAIL\]|WARNING' record hevm hevm test "${HEVM_ARGS[@]}" || failed=1
      ;;
    echidna)
      BAD='failed!|falsified' record echidna echidna harness/GuardProperties.sol \
        --contract GuardProperties --config echidna.yaml || failed=1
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
        echo "\$ echidna harness/GuardReach.sol --contract GuardReach --config echidna-reach.yaml"
        echidna harness/GuardReach.sol --contract GuardReach --config echidna-reach.yaml 2>&1
        echo "took $((SECONDS - started)) s"
      } | clean > "$out"
      reached=$(grep -cE '^reach_[0-9]+_[A-Za-z]+\(.*\): failed' "$out")
      echo "Verdicts the fuzz inputs reached: $reached of 11" | tee -a "$out"
      [ "$reached" = 11 ] || failed=1
      ;;
    mutants)
      echo "== mutants"
      out=docs/security/mutants.txt
      work=$(mktemp -d)
      "$UV" run python scripts/mutants.py "$work" > "$work/compiled.txt" || { failed=1; continue; }
      {
        echo "hevm, as above, against each of five bugs planted in copies of the guard by"
        echo "scripts/mutants.py. Each must be found, with a counterexample hevm validates."
        echo
      } > "$out"
      while read -r name what; do
        mkdir -p "$work/$name"
        cp -r harness foundry.symbolic.toml "$work/$name/"
        cp "$work/GuardCode-$name.sol" "$work/$name/harness/GuardCode.sol"
        started=$SECONDS
        (cd "$work/$name" && forge build --ast > /dev/null && hevm test "${HEVM_ARGS[@]}") 2>&1 | clean > "$work/$name.log"
        took=$((SECONDS - started))
        example=$(grep -A2 'Counterexample' "$work/$name.log" | grep -m 1 'calldata' | sed -E 's/^ *//')
        if grep -q 'Counterexample' "$work/$name.log" && grep -q '\[FAIL\]' "$work/$name.log"; then
          printf '%s: found in %s s. The bug: %s\n  %s\n\n' "$name" "$took" "$what" "$example" >> "$out"
        else
          printf '%s: NOT found, after %s s. The bug: %s\n\n' "$name" "$took" "$what" >> "$out"
          failed=1
        fi
      done < "$work/compiled.txt"
      cat "$out"
      rm -rf "$work"
      ;;
    *)
      echo "$tool isn't hevm, echidna, medusa, reach or mutants"
      failed=1
      ;;
  esac
done
exit "$failed"
