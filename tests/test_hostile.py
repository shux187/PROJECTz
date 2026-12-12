"""The payroll with tokens that misbehave as real ones do: one that takes a fee on transfers, one
that returns false, one that returns nothing, one with a block list, and one that calls back in."""

import boa
import pytest
from conftest import (
    BLOCKING_TOKEN,
    DAY,
    FALSE_TOKEN,
    FEE_TOKEN,
    REENTRANT_TOKEN,
    SCALE,
    SILENT_TOKEN,
    UNITS,
    deploy_payroll,
    hostile,
    model_earned,
    now,
    open_stream,
)

AMOUNT = 10_000 * UNITS
RATE = 10_000 * SCALE  # 0.01 a second
DAILY = RATE * DAY // SCALE  # 864 a day


def setup(source: str, name: str):
    """A hostile token, a payroll paying in it, and a funded employer and a worker."""
    token = hostile(source, name)
    payroll = deploy_payroll(token)
    employer, worker = boa.env.generate_address(), boa.env.generate_address()
    token.mint(employer, 10**9 * UNITS)
    with boa.env.prank(employer):
        token.approve(payroll.address, 2**256 - 1)
    return token, payroll, employer, worker


def test_a_token_that_takes_a_fee_is_refused():
    token, payroll, employer, worker = setup(FEE_TOKEN, "FeeToken")
    token.charge(True)
    with boa.env.prank(employer), boa.reverts("StreamingPayroll: the token didn't arrive in full"):
        payroll.open(worker, RATE, 0, 0, AMOUNT)
    token.charge(False)
    sid = open_stream(payroll, employer, worker, RATE, amount=AMOUNT)
    token.charge(True)
    with boa.env.prank(employer):
        with boa.reverts("StreamingPayroll: the token didn't arrive in full"):
            payroll.top_up(sid, UNITS)
        with boa.reverts("StreamingPayroll: the token didn't arrive in full"):
            payroll.top_up_many([sid], [UNITS])
    assert payroll.streams(sid).funded == AMOUNT


def test_a_token_that_returns_false_is_refused():
    token, payroll, employer, worker = setup(FALSE_TOKEN, "FalseToken")
    sid = open_stream(payroll, employer, worker, RATE, amount=AMOUNT)
    boa.env.time_travel(seconds=DAY)
    token.fail(True)
    with boa.env.prank(employer):
        with boa.reverts("StreamingPayroll: the token transfer failed"):
            payroll.open(worker, RATE, 0, 0, AMOUNT)
        with boa.reverts("StreamingPayroll: the token transfer failed"):
            payroll.top_up(sid, UNITS)
        with boa.reverts("StreamingPayroll: the token transfer failed"):
            payroll.cancel(sid)
    with boa.env.prank(worker), boa.reverts("StreamingPayroll: the token transfer failed"):
        payroll.withdraw(sid)
    stream = payroll.streams(sid)
    assert (stream.withdrawn, stream.cancelled) == (0, False)
    token.fail(False)
    with boa.env.prank(worker):
        assert payroll.withdraw(sid) == DAILY
    assert token.balanceOf(worker) == DAILY


def test_a_token_that_returns_nothing_works():
    token, payroll, employer, worker = setup(SILENT_TOKEN, "SilentToken")
    sid = open_stream(payroll, employer, worker, RATE, amount=AMOUNT)
    start = now()
    with boa.env.prank(employer):
        payroll.top_up(sid, AMOUNT)
        payroll.top_up_many([sid], [AMOUNT])
    boa.env.time_travel(seconds=DAY + 7)
    with boa.env.prank(worker):
        paid = payroll.withdraw(sid)
    assert paid == model_earned(RATE, start, start, 3 * AMOUNT, now())
    before = token.balanceOf(employer)
    with boa.env.prank(employer):
        payroll.cancel(sid)
    assert token.balanceOf(employer) - before == 3 * AMOUNT - paid
    assert token.balanceOf(worker) == paid
    assert token.balanceOf(payroll) == 0


def test_a_worker_the_token_blocks_can_t_stop_the_employer_cancelling():
    token, payroll, employer, worker = setup(BLOCKING_TOKEN, "BlockingToken")
    sid = open_stream(payroll, employer, worker, RATE, amount=AMOUNT)
    boa.env.time_travel(seconds=DAY)
    token.block(worker, True)
    with boa.env.prank(worker), boa.reverts("blocked"):
        payroll.withdraw(sid)
    before = token.balanceOf(employer)
    with boa.env.prank(employer):
        payroll.cancel(sid)
    assert token.balanceOf(employer) - before == AMOUNT - DAILY
    # What the worker earned waits for them.
    token.block(worker, False)
    with boa.env.prank(worker):
        assert payroll.withdraw(sid) == DAILY
    assert token.balanceOf(payroll) == 0


@pytest.mark.parametrize("inner", ["open", "top_up", "top_up_many", "cancel", "withdraw"])
@pytest.mark.parametrize("outer", ["withdraw", "top_up"])
def test_a_token_that_calls_back_in_is_kept_out(outer, inner):
    """The token calls back into the payroll from inside a transfer: one paying out, in withdraw,
    or one paying in, in top_up. Every function that changes a stream refuses it."""
    token, payroll, _, _ = setup(REENTRANT_TOKEN, "ReentrantToken")
    # The token itself is the employer and the worker, so its calls pass every check but the lock.
    token.mint(token.address, 10**9 * UNITS)
    token.approve_for_itself(payroll.address, 2**256 - 1)
    token.act(payroll.address, payroll.open.prepare_calldata(token.address, RATE, 0, 0, AMOUNT))
    sid = payroll.count()
    boa.env.time_travel(seconds=DAY)
    calls = {
        "open": payroll.open.prepare_calldata(token.address, RATE, 0, 0, UNITS),
        "top_up": payroll.top_up.prepare_calldata(sid, UNITS),
        "top_up_many": payroll.top_up_many.prepare_calldata([sid], [UNITS]),
        "cancel": payroll.cancel.prepare_calldata(sid),
        "withdraw": payroll.withdraw.prepare_calldata(sid),
    }
    token.attack(payroll.address, calls[inner])
    token.act(payroll.address, calls[outer])
    assert token.tried() and not token.got_in()
    # Only the outer call took effect.
    stream = payroll.streams(sid)
    assert payroll.count() == 1 and not stream.cancelled
    assert stream.funded == AMOUNT + (UNITS if outer == "top_up" else 0)
    assert stream.withdrawn == (DAILY if outer == "withdraw" else 0)
    assert token.balanceOf(payroll) == stream.funded - stream.withdrawn
    # Called on its own, not from inside a transfer, the same call goes through.
    token.act(payroll.address, calls[inner])
