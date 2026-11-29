#!/usr/bin/env bash
# The README's example: on a standalone xrpld, makes a treasury and its signers with
# examples/stage.rs, then with treasury sets it up, proposes two payments, has the signers sign them
# offline, shows one weight short of the quorum refused, and sends them out of order with tickets.
# It fails if any step does what it shouldn't.
#   XRPL_URL=http://127.0.0.1:5005 bash scripts/demo.sh
# Never point it at anything but a standalone test server: examples/stage.rs refuses any other.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
(cd "$root" && cargo build --quiet --locked --release --bin treasury --example stage)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$root/target/release/treasury" "$root/target/release/examples/stage" "$work/"
cd "$work"
url=${XRPL_URL:-http://127.0.0.1:5005}

# show prints a command as it could be typed. run runs one that must succeed, as a staged account
# if one is named, and refused one that must fail, saying what it should.
show() { printf '$'; printf ' %s' "$@"; printf '\n'; }
seed() { awk -v r="$1" '$1 == r { print $3 }' accounts.seeds; }
address() { awk -v r="$1" '$1 == r { print $2 }' accounts.seeds; }
run() {
  local role=$1
  shift
  if [ "$role" != - ]; then printf '# as %s\n' "$role"; fi
  show "$@"
  XRPL_SEED=$(seed "$role") XRPL_URL=$url "./$@"
  echo
}
refused() {
  local role=$1 expect=$2
  shift 2
  if [ "$role" != - ]; then printf '# as %s\n' "$role"; fi
  show "$@"
  local status=0
  XRPL_SEED=$(seed "$role") XRPL_URL=$url "./$@" > out.txt 2>&1 || status=$?
  cat out.txt
  if [ "$status" != 1 ] || ! grep -q -- "$expect" out.txt; then
    echo "That should have failed with exit status 1, saying \"$expect\", not $status." >&2
    exit 1
  fi
  echo "(exit status 1, as it should be)"
  echo
}

show stage "$url" accounts.seeds
./stage "$url" accounts.seeds
echo
treasury=$(address treasury)
payee=$(address payee)

run treasury treasury --standalone setup --signer "$(address alice):3" --signer "$(address bob):2" \
  --signer "$(address carol):2" --signer "$(address dave):1" --quorum 5 --tickets 3 --disable-master --send
run - treasury propose --treasury "$treasury" --pay 25 --to "$payee" --out rent.json
run - treasury propose --treasury "$treasury" --pay 4.5 --to "$payee" --tag 42 --out supplies.json

# Rent: bob and carol weigh 4, one short of 5, and the ledger won't take it.
run bob treasury sign rent.json
run carol treasury sign rent.json
refused - "short of the quorum of 5" treasury --standalone submit rent.json --send
run dave treasury sign rent.json
run - treasury status rent.json

# Supplies, on the later ticket, goes first: alice's 3 and bob's 2.
run alice treasury sign supplies.json
run bob treasury sign supplies.json
run - treasury --standalone submit supplies.json --send
run - treasury --standalone submit rent.json --send
run - treasury show --treasury "$treasury"
echo "Every step did what it should: one weight short was refused, and both payments went, out of order, on their tickets."
