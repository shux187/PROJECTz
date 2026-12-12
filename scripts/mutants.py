"""Plants bugs in copies of the payroll, one at a time, and runs the tests against each copy. Every
bug must make a test fail: one the tests missed would be a bug they can't see. Coverage shows the
tests run each line, and this shows they check what each line does.

    uv run python scripts/mutants.py           # prints a report, and fails if a bug survives

The tests are run first against the payroll as it is, where they must pass. Each run stops at its
first failing test, which the report names.
"""

import os
import pathlib
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCE = ROOT / "contracts" / "StreamingPayroll.vy"

# Each bug: a name, what it does, and the changes that plant it, as (the code, the code with it).
MUTANTS = [
    (
        "cliff",
        "pays from the start, through the cliff",
        [("    if t < s.cliff:\n        return 0", "    if t < s.start:\n        return 0")],
    ),
    (
        "round-up",
        "rounds what's earned up, not down",
        [
            (
                "    return s.rate * elapsed // SCALE",
                "    return (s.rate * elapsed + SCALE - 1) // SCALE",
            )
        ],
    ),
    (
        "lasts-floor",
        "rounds how long the funds last down, so the last unit is paid a second early",
        [
            (
                "    return total // rate + (1 if total % rate != 0 else 0)",
                "    return total // rate",
            )
        ],
    ),
    (
        "ran-out-late",
        "works out what's earned past the moment the funds run out, so pays more than them",
        [
            (
                "    if elapsed >= self._lasts(s.funded, s.rate):",
                "    if elapsed > self._lasts(s.funded, s.rate):",
            )
        ],
    ),
    (
        "cancel-takes-pay",
        "returns to the employer, on cancelling, what the worker has earned but not withdrawn",
        [
            (
                "    returned: uint256 = s.funded - earned",
                "    returned: uint256 = s.funded - s.withdrawn",
            ),
            (
                "    self.streams[stream_id].funded = earned",
                "    self.streams[stream_id].funded = s.withdrawn",
            ),
        ],
    ),
    (
        "cancel-twice",
        "lets a stream be cancelled again",
        [
            (
                '    assert not s.cancelled, "StreamingPayroll: the stream is already cancelled"\n',
                "",
            )
        ],
    ),
    (
        "anyone-withdraws",
        "lets anyone withdraw a worker's pay, to themselves",
        [
            (
                '    assert s.worker == msg.sender, "StreamingPayroll: only the worker can withdraw"\n',
                "",
            )
        ],
    ),
    (
        "anyone-cancels",
        "lets anyone cancel a stream, and take back its unearned funds",
        [
            (
                '    assert s.employer == msg.sender, "StreamingPayroll: only the employer can cancel"\n',
                "",
            )
        ],
    ),
    (
        "anyone-tops-up",
        "lets anyone top up an employer's stream",
        [
            (
                (
                    "    assert self.streams[stream_id].employer == msg.sender, "
                    '"StreamingPayroll: only the employer can top up"\n'
                ),
                "",
            )
        ],
    ),
    (
        "top-up-cancelled",
        "lets a cancelled stream be topped up, paying the worker past its end",
        [
            (
                (
                    "    assert not self.streams[stream_id].cancelled, "
                    '"StreamingPayroll: the stream is cancelled"\n'
                ),
                "",
            )
        ],
    ),
    (
        "too-full",
        "refuses a top up to exactly the most a stream can hold",
        [
            (
                "    assert funded <= MAX_FUNDED,",
                "    assert funded < MAX_FUNDED,",
            )
        ],
    ),
    (
        "backdated",
        "lets a stream start in the past, paying for time before it was opened",
        [
            (
                '    assert begins >= block.timestamp, "StreamingPayroll: the start is in the past"\n',
                "",
            )
        ],
    ),
    (
        "batch-pull",
        "takes only the first amount of a batch, but adds them all",
        [("    self._pull(msg.sender, total)", "    self._pull(msg.sender, amounts[0])")],
    ),
    (
        "withdrawn-reset",
        "records only the latest withdrawal, so a worker can withdraw the same pay again",
        [
            (
                "    self.streams[stream_id].withdrawn = s.withdrawn + amount",
                "    self.streams[stream_id].withdrawn = amount",
            )
        ],
    ),
    (
        "fee-taken",
        "accepts a token that delivers less than the amount sent",
        [
            (
                (
                    "    assert staticcall TOKEN.balanceOf(self) == before + amount, "
                    '"StreamingPayroll: the token didn\'t arrive in full"\n'
                ),
                "",
            )
        ],
    ),
    (
        "false-success",
        "ignores a token's refusal to pay out",
        [
            (
                (
                    "    ok: bool = extcall TOKEN.transfer(to, amount, default_return_value=True)\n"
                    '    assert ok, "StreamingPayroll: the token transfer failed"'
                ),
                "    ok: bool = extcall TOKEN.transfer(to, amount, default_return_value=True)",
            )
        ],
    ),
    (
        "reentrant-open",
        "drops the lock on open, so a token can call back into it, or into another function from it",
        [("@nonreentrant\ndef open(", "def open(")],
    ),
    (
        "reentrant-top-up",
        "drops the lock on top_up, so a token can call back into it, or into another function from it",
        [("@nonreentrant\ndef top_up(", "def top_up(")],
    ),
    (
        "reentrant-top-up-many",
        "drops the lock on top_up_many, so a token can call back into it, or into another function from it",
        [("@nonreentrant\ndef top_up_many(", "def top_up_many(")],
    ),
    (
        "reentrant-withdraw",
        "drops the lock on withdraw, so a token can call back into it, or into another function from it",
        [("@nonreentrant\ndef withdraw(", "def withdraw(")],
    ),
    (
        "reentrant-cancel",
        "drops the lock on cancel, so a token can call back into it, or into another function from it",
        [("@nonreentrant\ndef cancel(", "def cancel(")],
    ),
    (
        "runs-out-on",
        "says a cancelled stream runs out when its funds would have, not when it ended",
        [("    if s.cancelled:\n        return s.ended\n", "")],
    ),
]


def plant(source: str, changes: list[tuple[str, str]]) -> str:
    for old, new in changes:
        if source.count(old) != 1:
            sys.exit(f"the code to change isn't in the payroll exactly once: {old!r}")
        source = source.replace(old, new)
    return source


def run_tests(path: pathlib.Path) -> tuple[int, str, float]:
    """Runs the tests against the payroll at path, stopping at the first failure, and returns the
    exit status, the first failing test and how long it took."""
    started = time.monotonic()
    result = subprocess.run(
        [sys.executable, "-m", "pytest", "-x", "-q", "-p", "no:cacheprovider"],
        cwd=ROOT,
        env={**os.environ, "PAYROLL_SOURCE": str(path)},
        capture_output=True,
        text=True,
        check=False,
    )
    took = time.monotonic() - started
    # pytest's summary line: FAILED tests/test_x.py::test_name[its parameters] - why
    failed = next(
        (
            line.removeprefix("FAILED ").split(" - ")[0]
            for line in result.stdout.splitlines()
            if line.startswith("FAILED ")
        ),
        "",
    )
    if not failed and result.returncode not in (0, 1):
        failed = result.stdout.strip().splitlines()[-1] if result.stdout.strip() else "no output"
    return result.returncode, failed, took


def main() -> None:
    original = SOURCE.read_text(encoding="utf-8")
    survived = 0
    with tempfile.TemporaryDirectory() as work:
        path = pathlib.Path(work) / "StreamingPayroll.vy"
        path.write_text(original, encoding="utf-8")
        status, failed, took = run_tests(path)
        print(
            f"The payroll as it is: the tests {'pass' if status == 0 else 'FAIL'}, in {took:.0f} s"
        )
        if status != 0:
            sys.exit(f"the tests must pass on the payroll as it is first: {failed}")
        print()
        for name, what, changes in MUTANTS:
            path.write_text(plant(original, changes), encoding="utf-8")
            status, failed, took = run_tests(path)
            if status == 1 and failed:
                print(f"{name}: found in {took:.0f} s, by {failed}\n  The bug {what}.")
            else:
                survived += 1
                print(
                    f"{name}: NOT FOUND (exit status {status}, {took:.0f} s) {failed}\n  The bug {what}."
                )
    print()
    print(f"{len(MUTANTS) - survived} of {len(MUTANTS)} planted bugs found.")
    if survived:
        sys.exit(1)


if __name__ == "__main__":
    main()
