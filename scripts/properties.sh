#!/usr/bin/env bash
# Runs the Solidity harness in harness/ against the guard's compiled bytecode. hevm proves its
# check_ property for every input, and Echidna and Medusa fuzz both its properties. Each tool's
# output goes to docs/security/, without this machine's paths, and the script fails if any
# property breaks, or hevm can't settle one.
#   bash scripts/properties.sh [hevm] [echidna] [medusa]
# Needs forge, hevm, bitwuzla, echidna, medusa, solc 0.8.34 and crytic-compile on PATH, and
# harness/GuardCode.sol up to date (uv run python scripts/harness.py --check).
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p docs/security || exit 1
tools=("$@")
[ ${#tools[@]} -eq 0 ] && tools=(hevm echidna medusa)
export FOUNDRY_CONFIG=foundry.symbolic.toml
failed=0

# record NAME COMMAND...: runs the command, keeps its output in docs/security/NAME.txt, and
# succeeds only if it did and the output has none of the words given in BAD.
record() {
  local name=$1 out status
  shift
  out="docs/security/$name.txt"
  echo "== $name"
  {
    echo "\$ $*"
    "$@" 2>&1
    echo "exit status: $?"
  } | sed -E -e "s#$PWD/##g" -e 's/\x1b\[[0-9;]*m//g' -e 's#/home/[^/ ]+#~#g' > "$out" || return 1
  tail -n 25 "$out"
  status=$(tail -n 1 "$out")
  [ "$status" = "exit status: 0" ] || return 1
  if [ -n "${BAD:-}" ] && grep -Eq "$BAD" "$out"; then
    echo "$name: the output has $BAD"
    return 1
  fi
}

for tool in "${tools[@]}"; do
  case $tool in
    hevm)
      forge build --ast > /dev/null || { failed=1; continue; }
      # hevm marks a property FAIL when it finds a counterexample, or can't explore it fully. Its
      # iteration limit is for loops, and there are none but the harness's 19 cases of decimals,
      # so it's set well above them.
      BAD='\[FAIL\]|WARNING' record hevm hevm test --root . --prefix check --solver bitwuzla \
        --num-solvers 2 --smt-timeout 300 --max-iterations 64 || failed=1
      ;;
    echidna)
      BAD='failed!|falsified' record echidna echidna harness/GuardProperties.sol \
        --contract GuardProperties --config echidna.yaml || failed=1
      ;;
    medusa)
      BAD='\[FAILED\]' record medusa medusa fuzz --config medusa.json || failed=1
      ;;
    *)
      echo "$tool isn't hevm, echidna or medusa"
      failed=1
      ;;
  esac
done
exit "$failed"
