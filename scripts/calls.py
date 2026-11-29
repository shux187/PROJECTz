"""Counts the call and create opcodes in the guard's runtime bytecode, as the pinned Vyper compiles
it, and fails unless there are exactly two, both STATICCALL: one in _round, which reads either
feed's latest round, and one in _decimals. That's the evidence that the guard never calls the
ecrecover or identity precompiles, which would need a call of their own, and it copies memory with
MCOPY instead. The security report relies on it, for PYSEC-2025-33.

    uv run python scripts/calls.py
"""

import pathlib
import sys

import vyper
from vyper.compiler import compile_code

SOURCE = pathlib.Path(__file__).resolve().parent.parent / "contracts" / "StalePriceGuard.vy"
EXPECTED = {"STATICCALL": 2, "CALL": 0, "DELEGATECALL": 0, "CALLCODE": 0, "CREATE": 0, "CREATE2": 0}


def main() -> None:
    compiled = compile_code(SOURCE.read_text(encoding="utf-8"), output_formats=["opcodes_runtime"])
    opcodes = compiled["opcodes_runtime"].split()
    print(f"contracts/StalePriceGuard.vy, compiled with Vyper {vyper.__version__}:")
    counts = {op: opcodes.count(op) for op in [*EXPECTED, "MCOPY"]}
    for op, count in counts.items():
        print(f"{op:<13} {count}")
    wrong = {op: n for op, n in EXPECTED.items() if counts[op] != n}
    if wrong:
        sys.exit(f"unexpected call opcodes: {wrong}")
    print("Two call instructions, both STATICCALL, and no other call or create.")


if __name__ == "__main__":
    main()
