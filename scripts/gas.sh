#!/usr/bin/env bash
# Measures the payroll's gas on a local anvil chain, from each transaction's receipt: it deploys the
# payroll and a test token, opens streams, withdraws from one, tops streams up, one at a time and in
# batches of 1, 10 and 100, and cancels one partway, all from anvil's own unlocked test accounts.
# It writes the figures to docs/gas.txt, which the README quotes.
#
#   bash scripts/gas.sh           # writes docs/gas.txt
#   bash scripts/gas.sh --check   # fails if docs/gas.txt isn't what it measures now
#
# Needs anvil and cast on PATH, and the pinned Vyper: uv run vyper, or the one VYPER names. The
# figures depend only on the compiled code and the hardfork, so they're the same on every run.
set -euo pipefail
cd "$(dirname "$0")/.."
PORT=${PORT:-8593}
RPC=http://127.0.0.1:$PORT
OUT=docs/gas.txt

vyper_() {
  if [ -n "${VYPER:-}" ]; then "$VYPER" "$@"; else "${UV:-uv}" run vyper "$@"; fi
}

anvil --port "$PORT" --hardfork prague --silent &
ANVIL=$!
trap 'kill "$ANVIL" 2> /dev/null' EXIT
for _ in $(seq 100); do
  cast chain-id --rpc-url "$RPC" > /dev/null 2>&1 && break
  sleep 0.1
done

# The first three of anvil's unlocked test accounts.
read -r -a ACCOUNTS < <(cast rpc --rpc-url "$RPC" eth_accounts | tr -d '[]"' | tr ',' ' ')
EMPLOYER=${ACCOUNTS[0]} WORKER=${ACCOUNTS[1]} OTHER=${ACCOUNTS[2]}

# send FROM ARGS...: sends a transaction from an unlocked account, and prints its hash.
send() {
  local from=$1
  shift
  cast send --rpc-url "$RPC" --unlocked --from "$from" --async "$@"
}

# receipt HASH FIELD: one field of a transaction's receipt, which must have succeeded.
receipt() {
  case $(cast receipt --rpc-url "$RPC" "$1" status) in
    true | 1 | "1 (success)") ;;
    *)
      echo "transaction $1 failed" >&2
      exit 1
      ;;
  esac
  cast receipt --rpc-url "$RPC" "$1" "$2"
}

later() {
  cast rpc --rpc-url "$RPC" evm_increaseTime "$1" > /dev/null
  cast rpc --rpc-url "$RPC" evm_mine > /dev/null
}

lines=()
# measure LABEL FROM ARGS...: sends the transaction and records its gas.
measure() {
  local label=$1 hash
  shift
  hash=$(send "$@")
  lines+=("$(printf '%-40s %9s' "$label" "$(receipt "$hash" gasUsed)")")
}

token_code=$(vyper_ -f bytecode contracts/MockToken.vy)
payroll_code=$(vyper_ -f bytecode contracts/StreamingPayroll.vy)
hash=$(send "$EMPLOYER" --create "$token_code" "constructor(string,string,uint8)" "Test USD" tUSD 6)
TOKEN=$(receipt "$hash" contractAddress)
hash=$(send "$EMPLOYER" --create "$payroll_code" "constructor(address)" "$TOKEN")
lines+=("$(printf '%-40s %9s' "deploy the payroll" "$(receipt "$hash" gasUsed)")")
PAYROLL=$(receipt "$hash" contractAddress)

receipt "$(send "$EMPLOYER" "$TOKEN" "mint(address,uint256)" "$EMPLOYER" 1000000000000000)" status > /dev/null
receipt "$(send "$EMPLOYER" "$TOKEN" "approve(address,uint256)" "$PAYROLL" "$(cast max-uint)")" status > /dev/null

# A salary of 3,000 tUSD a month, of 30 days, funded for a month.
MONTH=2592000
SALARY=3000000000
# cast prints a large number with its approximation after it, in brackets.
RATE=$(cast call --rpc-url "$RPC" "$PAYROLL" "rate_for(uint256,uint256)(uint256)" "$SALARY" "$MONTH" | cut -d' ' -f1)
OPEN="open(address,uint256,uint256,uint256,uint256)"
measure "open a stream" "$EMPLOYER" "$PAYROLL" "$OPEN" "$WORKER" "$RATE" 0 0 "$SALARY"
measure "open another" "$EMPLOYER" "$PAYROLL" "$OPEN" "$OTHER" "$RATE" 0 0 "$SALARY"
later 86400
measure "withdraw, the first time" "$WORKER" "$PAYROLL" "withdraw(uint256)" 1
later 86400
measure "withdraw again, a day later" "$WORKER" "$PAYROLL" "withdraw(uint256)" 1
measure "top up a stream" "$EMPLOYER" "$PAYROLL" "top_up(uint256,uint256)" 1 "$SALARY"

# 100 streams in all, for the batches, each to one of two workers.
for i in $(seq 3 100); do
  worker=$WORKER
  [ $((i % 2)) = 0 ] && worker=$OTHER
  send "$EMPLOYER" "$PAYROLL" "$OPEN" "$worker" "$RATE" 0 0 "$SALARY" > /dev/null
done
[ "$(cast call --rpc-url "$RPC" "$PAYROLL" "count()(uint256)" | cut -d' ' -f1)" = 100 ] || {
  echo "the payroll doesn't have 100 streams" >&2
  exit 1
}
for n in 1 10 100; do
  ids=$(seq -s, 1 "$n")
  amounts=$(for _ in $(seq "$n"); do printf '%s,' "$SALARY"; done)
  amounts=${amounts%,}
  label="top up $n streams in a batch"
  [ "$n" = 1 ] && label="top up 1 stream in a batch"
  measure "$label" "$EMPLOYER" "$PAYROLL" "top_up_many(uint256[],uint256[])" "[$ids]" "[$amounts]"
done
later 86400
measure "cancel a stream partway" "$EMPLOYER" "$PAYROLL" "cancel(uint256)" 2

table=$(
  echo "Gas each transaction used, from its receipt, on a local anvil chain (hardfork prague), for"
  echo "contracts/StreamingPayroll.vy compiled with Vyper $(vyper_ --version | cut -d+ -f1), with a plain"
  echo "ERC-20 test token of 6 decimals. Written by scripts/gas.sh."
  echo
  printf '%s\n' "${lines[@]}"
)
if [ "${1:-}" = --check ]; then
  if [ "$table" != "$(cat "$OUT")" ]; then
    echo "$OUT isn't what scripts/gas.sh measures now:"
    diff <(echo "$table") "$OUT" || true
    exit 1
  fi
  echo "$OUT is what scripts/gas.sh measures now:"
  echo "$table"
  exit 0
fi
mkdir -p docs
echo "$table" > "$OUT"
echo "$table"
