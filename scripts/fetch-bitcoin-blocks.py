#!/usr/bin/env python3
"""Fetches real Bitcoin blocks for the tests, and writes testdata/bitcoin-blocks.json.

    python3 scripts/fetch-bitcoin-blocks.py

For each block it keeps the Merkle root from the header and the txids, both as Blockstream's
Esplora API gives them, in the reversed order block explorers show. The tests compute each root
from the txids themselves, so the block headers are an independent reference.

The blocks are fixed, so running it again gives the same file: the genesis block, block 170 (the
first payment between people), block 100,000, blocks of a few hundred transactions from 2012 and
2014, the block that activated SegWit, and the fourth halving's block, with over 3,000.
"""

import json
import sys
import time
import urllib.request
from pathlib import Path

API = "https://blockstream.info/api"
HEIGHTS = [0, 170, 100_000, 200_000, 300_000, 481_824, 840_000]
OUT = Path(__file__).resolve().parent.parent / "testdata" / "bitcoin-blocks.json"


def get(path, as_json=True):
    req = urllib.request.Request(API + path, headers={"User-Agent": "merkle-lab-fixtures/1.0"})
    for attempt in range(4):
        try:
            with urllib.request.urlopen(req, timeout=60) as resp:
                body = resp.read().decode()
            return json.loads(body) if as_json else body.strip()
        except OSError:
            if attempt == 3:
                raise
            time.sleep(2 * (attempt + 1))


def main():
    blocks = []
    for height in HEIGHTS:
        block_hash = get(f"/block-height/{height}", as_json=False)
        header = get(f"/block/{block_hash}")
        txids = get(f"/block/{block_hash}/txids")
        if len(txids) != header["tx_count"]:
            sys.exit(f"block {height}: {len(txids)} txids, but the header says {header['tx_count']}")
        blocks.append(
            {
                "height": height,
                "hash": block_hash,
                "merkle_root": header["merkle_root"],
                "txids": txids,
            }
        )
        print(f"block {height}: {len(txids)} transactions")
    OUT.write_text(json.dumps(blocks, indent=1) + "\n", encoding="utf-8", newline="\n")
    print(f"wrote {OUT}")


if __name__ == "__main__":
    main()
