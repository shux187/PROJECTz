#!/usr/bin/env python3
"""Fetches real mainnet transactions for the tests, and writes testdata/mainnet.json.

    python3 scripts/fetch-fixtures.py

Each fixture holds a transaction's raw hex, and what Blockstream's Esplora API says about it:
its txid, size, weight, and each output's value, type and address. The tests parse the hex
themselves and compare, so the API is an independent reference, as btcd is.

It takes three well-known transactions, then searches one fixed block, 900,000, for transactions
with each kind of output and input, so running it again gives the same fixtures.
"""

import json
import sys
import time
import urllib.request

API = "https://blockstream.info/api"
BLOCK_HEIGHT = 900_000
# The genesis block's coinbase, the 10,000-bitcoin pizza payment, and the first spend of a
# Taproot output.
FAMOUS = {
    # These are public transaction ids, which gitleaks mistakes for access tokens.
    "genesis_coinbase": "4a5e1e4baab89f3a32518a88c31bc87f618f76673e2cc77ab2127b7afdeda33b",  # gitleaks:allow
    "pizza": "a1075db55d416d3ca199f55b6084e2115b9345e16c5cf302fc80e9d5fbf5d48d",  # gitleaks:allow
    "first_taproot_spend": "33e794d097969002ee05d336686fc03c9e15a597c1b9827669460fac98799036",  # gitleaks:allow
}
# What to look for in the block: a name, and a test on Esplora's JSON for a transaction.
WANTED = {
    "coinbase_with_witness": lambda t: t["vin"][0].get("is_coinbase"),
    "pays_p2pkh": lambda t: any(o["scriptpubkey_type"] == "p2pkh" for o in t["vout"]),
    "pays_p2sh": lambda t: any(o["scriptpubkey_type"] == "p2sh" for o in t["vout"]),
    "pays_p2wpkh": lambda t: any(o["scriptpubkey_type"] == "v0_p2wpkh" for o in t["vout"]),
    "pays_p2wsh": lambda t: any(o["scriptpubkey_type"] == "v0_p2wsh" for o in t["vout"]),
    "pays_p2tr": lambda t: any(o["scriptpubkey_type"] == "v1_p2tr" for o in t["vout"]),
    "has_op_return": lambda t: any(o["scriptpubkey_type"] == "op_return" for o in t["vout"]),
    "spends_p2wsh": lambda t: any((i.get("prevout") or {}).get("scriptpubkey_type") == "v0_p2wsh" for i in t["vin"]),
    "spends_p2tr": lambda t: any((i.get("prevout") or {}).get("scriptpubkey_type") == "v1_p2tr" for i in t["vin"]),
    "spends_p2sh_wrapped_segwit": lambda t: any(
        (i.get("prevout") or {}).get("scriptpubkey_type") == "p2sh" and i.get("witness") for i in t["vin"]
    ),
    "legacy_no_witness": lambda t: not t["vin"][0].get("is_coinbase") and not any(i.get("witness") for i in t["vin"]),
}


def get(path, as_json=True):
    req = urllib.request.Request(API + path, headers={"User-Agent": "btctx-fixtures/1.0"})
    for attempt in range(4):
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                body = resp.read().decode()
            return json.loads(body) if as_json else body.strip()
        except OSError:
            if attempt == 3:
                raise
            time.sleep(2 * (attempt + 1))


def fixture(name, info):
    raw = get(f"/tx/{info['txid']}/hex", as_json=False)
    return {
        "name": name,
        "txid": info["txid"],
        "hex": raw,
        "version": info["version"],
        "locktime": info["locktime"],
        "size": info["size"],
        "weight": info["weight"],
        "outputs": [
            {
                "value": o["value"],
                "scriptpubkey": o["scriptpubkey"],
                "type": o["scriptpubkey_type"],
                "address": o.get("scriptpubkey_address", ""),
            }
            for o in info["vout"]
        ],
    }


def main():
    fixtures = []
    for name, txid in FAMOUS.items():
        fixtures.append(fixture(name, get(f"/tx/{txid}")))
        print(f"{name}: {txid}", file=sys.stderr)

    block = get(f"/block-height/{BLOCK_HEIGHT}", as_json=False)
    found = {}
    start = 0
    while len(found) < len(WANTED) and start < 25 * 40:
        page = get(f"/block/{block}/txs/{start}")
        if not page:
            break
        for t in page:
            for name, test in WANTED.items():
                if name not in found and test(t):
                    found[name] = t
        start += 25
    for name in WANTED:
        if name in found:
            fixtures.append(fixture(name, found[name]))
            print(f"{name}: {found[name]['txid']}", file=sys.stderr)
        else:
            print(f"{name}: none in the first {start} transactions of block {BLOCK_HEIGHT}", file=sys.stderr)

    with open("testdata/mainnet.json", "w", encoding="utf-8", newline="\n") as out:
        json.dump({"source": API, "block_height": BLOCK_HEIGHT, "fixtures": fixtures}, out, indent=1)
        out.write("\n")
    print(f"wrote {len(fixtures)} fixtures", file=sys.stderr)


if __name__ == "__main__":
    main()
