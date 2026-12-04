#!/usr/bin/env bash
# Builds the properties in test/symbolic with Foundry's symbolic profile, and has hevm prove each
# check_ property on the compiled bytecode, for every input.
#   bash scripts/symbolic.sh [hevm options...]
# Needs forge, hevm and bitwuzla on PATH. The profile keeps the ASTs and storage layouts hevm
# reads, and keeps `new` a real CREATE. hevm's iteration limit is for loops, and the properties'
# only loops are the draw's binary search over four purchases and the rehashing of a word in the
# biased tail, which they never take twice, so it's set well above them. By default hevm asks its
# solver about a loop's branch only from the second visit, and follows both ways on the first. A
# word below the tail then also follows the impossible way into the rehashing loop, and never
# leaves it, so --ask-smt-iterations 0 has the solver rule that way out on the first visit.
set -euo pipefail
cd "$(dirname "$0")/.."
FOUNDRY_PROFILE=symbolic forge build --ast > /dev/null
hevm test --root . --prefix check --solver bitwuzla --num-solvers 2 --smt-timeout 300 --max-iterations 64 \
  --ask-smt-iterations 0 "$@"
