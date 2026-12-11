"""Runs the payroll's bytecode on a Base node, by eth_call, which deploys nothing and spends nothing.
It checks the node is Base Sepolia's, or Base's with --mainnet, then that the node runs the newer
opcodes the compiled payroll uses, and then that the payroll's own initcode deploys there, with
Circle's test USDC as its token, giving back the runtime code the pinned Vyper compiles.

    uv run python scripts/on_base.py              # Base Sepolia, through its public RPC
    uv run python scripts/on_base.py --mainnet    # Base, through its public RPC
    uv run python scripts/on_base.py --rpc URL    # another RPC of either
"""

import argparse
import json
import pathlib
import sys
import urllib.request

from vyper.compiler import compile_code

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCE = ROOT / "contracts" / "StreamingPayroll.vy"
CHAINS = {
    84532: (
        "Base Sepolia",
        "https://sepolia.base.org",
        "0x036CbD53842c5426634e7929541eC2318f3dCF7e",
    ),
    8453: ("Base", "https://mainnet.base.org", "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913"),
}
# PUSH1 42, PUSH0, TSTORE; PUSH0, TLOAD; PUSH0, MSTORE: 42 goes through transient storage to memory.
# PUSH1 32, PUSH0, PUSH1 32, MCOPY: memory's first word is copied to its second. PUSH1 32, PUSH1 32,
# RETURN: the second word is returned, so 42 comes back only if all four opcodes ran.
PROBE = "0x602a5f5d5f5c5f5260205f60205e60206020f3"


def rpc(url: str, method: str, params: list) -> str:
    request = urllib.request.Request(
        url,
        data=json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode(),
        headers={"Content-Type": "application/json", "User-Agent": "streaming-payroll-check"},
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        answer = json.load(response)
    if "error" in answer:
        sys.exit(f"{method} failed: {answer['error']}")
    return answer["result"]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--mainnet", action="store_true", help="Base, not Base Sepolia")
    parser.add_argument("--rpc", help="the RPC to ask, rather than the chain's public one")
    args = parser.parse_args()
    expected = 8453 if args.mainnet else 84532
    name, public, usdc = CHAINS[expected]
    url = args.rpc or public

    chain = int(rpc(url, "eth_chainId", []), 16)
    if chain != expected:
        sys.exit(f"the RPC is for chain {chain}, not {name}'s, {expected}")
    block = int(rpc(url, "eth_blockNumber", []), 16)
    print(f"{name}, chain {chain}, at block {block}, through {url}")

    probe = int(rpc(url, "eth_call", [{"data": PROBE}, hex(block)]), 16)
    if probe != 42:
        sys.exit(f"the opcode probe gave {probe}, not 42")
    print("PUSH0, TSTORE, TLOAD and MCOPY run: the probe gave back 42")

    compiled = compile_code(
        SOURCE.read_text(encoding="utf-8"), output_formats=["bytecode", "bytecode_runtime"]
    )
    initcode = compiled["bytecode"] + usdc.removeprefix("0x").lower().rjust(64, "0")
    runtime = rpc(url, "eth_call", [{"data": initcode}, hex(block)])
    expected_runtime = compiled["bytecode_runtime"].lower()
    # The deployed code is the compiled runtime code, then the token's address, as an immutable.
    if not runtime.lower().startswith(expected_runtime):
        sys.exit("the payroll's initcode didn't give back its compiled runtime code")
    token = "0x" + runtime[len(expected_runtime) :][-40:]
    if token.lower() != usdc.lower():
        sys.exit(f"the deployed code holds the token {token}, not {usdc}")
    print(
        f"The payroll's initcode deploys, with USDC at {usdc} as its token: "
        f"{(len(runtime) - 2) // 2} bytes of code, the compiled runtime code and the token's address"
    )


if __name__ == "__main__":
    main()
