#!/bin/sh
# The README's example: stages a pool on a standalone xrpld with examples/market, then runs every
# ammlens command on it, and votes. It fails if a command fails, or if the vote leaves the pool with
# any fee but the one predicted, which ammlens itself checks.
#   XRPL_URL=http://127.0.0.1:5005 sh scripts/demo.sh
# Never point it at anything but a standalone test server: examples/market refuses any other.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
(cd "$root" && go build -o "$work/ammlens" ./cmd/ammlens && go build -o "$work/market" ./examples/market)
cd "$work"

run() {
  echo "\$ $*"
  "./$@"
  echo
}

run market --seed-file provider.seed > staged.txt
cat staged.txt
issuer=$(awk '/^issuer / { print $2 }' staged.txt)
usd="USD.$issuer"

run ammlens pool XRP "$usd"
run ammlens swap XRP "$usd" --in 100:XRP
run ammlens swap XRP "$usd" --out 100:"$usd"
run ammlens depth XRP "$usd" --sizes 1:XRP,10:XRP,100:XRP,1000:XRP
run ammlens deposit XRP "$usd" --in 500:XRP
run ammlens withdraw XRP "$usd" --out 250:"$usd"
run ammlens position XRP "$usd" --deposited 10000:XRP,25000:"$usd" --tokens 15811388.30084
XRPL_SEED=$(cat provider.seed) run ammlens --standalone vote XRP "$usd" --fee 300 --send
echo "Every command worked, and the vote set the fee predicted."
