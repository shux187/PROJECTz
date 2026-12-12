#!/usr/bin/env bash
# Runs the workflow's handler end to end on a local chain: starts anvil, builds the contracts, and
# runs workflow/e2e_test.go against them, which deploys them, makes the payments and the carrier's
# records, and has the handler refund what's due through the mock forwarder. Its output, with the
# test's account of each step, is written to docs/workflow-e2e.txt.
#   bash scripts/e2e.sh
# Needs forge, anvil, cast and Go on PATH. anvil's accounts are unlocked, so no key is needed.
set -uo pipefail
cd "$(dirname "$0")/.."
PORT=${E2E_PORT:-8545}
RPC="http://127.0.0.1:$PORT"
forge build > /dev/null || exit 1
anvil --port "$PORT" --silent &
anvil=$!
trap 'kill "$anvil" 2> /dev/null' EXIT
for _ in $(seq 1 50); do
  cast chain-id --rpc-url "$RPC" > /dev/null 2>&1 && break
  sleep 0.2
done
mkdir -p docs
(cd workflow && E2E_RPC="$RPC" go test -tags e2e -run '^TestEndToEnd$' -count=1 -v ./...) 2>&1 \
  | sed -E -e "s#$PWD/##g" -e 's#/home/[^/ ]+#~#g' -e 's/[[:space:]]*\(?[0-9.]+s\)?$//' | tee docs/workflow-e2e.txt
exit "${PIPESTATUS[0]}"
