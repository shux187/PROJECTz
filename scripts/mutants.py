"""Plants five bugs in copies of the guard, one each, and writes each copy's initcode, as
harness/GuardCode.sol has it, into the folder given, for scripts/properties.sh to run hevm against.
Each bug moves a boundary by one, so a proof that can't fail would miss them. It prints each bug's
name and what it is, one a line, and changes nothing in the repository.

    uv run python scripts/mutants.py <folder>
"""

import pathlib
import sys

import vyper
from vyper.compiler import compile_code

SOURCE = pathlib.Path(__file__).resolve().parent.parent / "contracts" / "StalePriceGuard.vy"
MUTANTS = {
    "grace": (
        "if block.timestamp - r.started_at <= GRACE:",
        "if block.timestamp - r.started_at < GRACE:",
        "the grace period's last second is taken as past it",
    ),
    "stale": (
        "if block.timestamp - r.updated_at > MAX_AGE:",
        "if block.timestamp - r.updated_at >= MAX_AGE:",
        "an answer exactly the maximum age old is refused",
    ),
    "bound": (
        "if answer > MAX_PRICE // scale:",
        "if answer >= MAX_PRICE // scale:",
        "a price exactly at the upper bound is refused",
    ),
    "decimals": (
        "if decimals > MAX_DECIMALS:",
        "if decimals >= MAX_DECIMALS:",
        "a feed of 18 decimals is refused",
    ),
    "round": (
        "r.answered_in < r.round_id",
        "r.answered_in <= r.round_id",
        "an answer computed in its own round is taken as unfinished",
    ),
}


def main() -> None:
    out = pathlib.Path(sys.argv[1])
    source = SOURCE.read_text(encoding="utf-8")
    for name, (old, new, what) in MUTANTS.items():
        if source.count(old) != 1:
            sys.exit(f"{name}: the line to change isn't in the contract exactly once")
        code = compile_code(source.replace(old, new), output_formats=["bytecode"])["bytecode"]
        (out / f"GuardCode-{name}.sol").write_text(
            "// SPDX-License-Identifier: MIT\n"
            f"// A planted bug, {name}: {what}. Vyper {vyper.__version__}.\n"
            "pragma solidity 0.8.34;\n\n"
            "library GuardCode {\n"
            f'    bytes internal constant INITCODE = hex"{code.removeprefix("0x")}";\n'
            "}\n",
            encoding="utf-8",
            newline="\n",
        )
        print(name, what)


if __name__ == "__main__":
    main()
