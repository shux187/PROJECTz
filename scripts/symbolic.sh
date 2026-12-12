#!/usr/bin/env bash
# Builds the properties in test/symbolic with Foundry's symbolic profile, and has hevm prove each
# check_ property on the compiled bytecode, for every input.
#   bash scripts/symbolic.sh [hevm options...]
# Needs forge, hevm and bitwuzla on PATH. The profile keeps the ASTs and storage layouts hevm
# reads, and keeps `new` a real CREATE. The properties have no loops of their own, and the
# escrow's only loop is the five rounds of encodeWorkflowName's, which runs in the constructor, on
# concrete values, so hevm's iteration limit is set well above it. hevm reads every artifact in
# out/, and one left by another build, such as forge test's, has no AST, which hevm refuses, so the
# build starts clean. hevm replaces this script's shell, so a timeout around the script stops hevm
# itself, even one that signals only its own child, as Ubuntu 26.04's does.
set -euo pipefail
cd "$(dirname "$0")/.."
FOUNDRY_PROFILE=symbolic forge clean
FOUNDRY_PROFILE=symbolic forge build --ast > /dev/null
exec hevm test --root . --prefix check --solver bitwuzla --num-solvers 2 --smt-timeout 300 --max-iterations 64 "$@"
