#!/usr/bin/env bash
# Builds the properties in test/symbolic with Foundry's symbolic profile, and has hevm prove each
# check_ property on the compiled bytecode, for every input.
#   bash scripts/symbolic.sh [hevm options...]
# Needs forge, hevm and bitwuzla on PATH. The profile keeps the ASTs and storage layouts hevm
# reads, and keeps `new` a real CREATE. hevm's iteration limit is for loops, and the properties'
# only loops are the draw's binary search over four purchases and the rehashing of a word in the
# biased tail, which they never take twice, so it's set well above them. hevm reads every artifact
# in out/, and one left by another build, such as forge test's, has no AST, which hevm refuses, so
# the build starts clean. hevm replaces this script's shell, so a timeout around the script stops
# hevm itself, even one that signals only its own child, as Ubuntu 26.04's does.
set -euo pipefail
cd "$(dirname "$0")/.."
FOUNDRY_PROFILE=symbolic forge clean
FOUNDRY_PROFILE=symbolic forge build --ast > /dev/null
exec hevm test --root . --prefix check --solver bitwuzla --num-solvers 2 --smt-timeout 300 --max-iterations 64 "$@"
