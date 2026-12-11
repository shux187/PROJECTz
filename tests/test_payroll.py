"""The payroll on titanoboa's local EVM. Streams earn by the second, exactly as the model in
conftest.py says. The cliff holds pay back. Cancelling keeps what's earned for the worker and
returns the rest. Top ups, one at a time or a payroll at once, make a stream last longer. Only
the employer, or only the worker, can do what each may."""

import boa
import pytest
from conftest import (
    DAY,
    MAX_FUNDED,
    MAX_TIME,
    MONTH,
    PAYROLL,
    SCALE,
    UNITS,
    deploy_payroll,
    deployer,
    fund,
    model_earned,
    now,
    open_stream,
)
from eth.exceptions import Revert
from eth_abi import encode
from eth_utils import function_signature_to_4byte_selector

AMOUNT = 10_000 * UNITS


def names(logs) -> list[str]:
    return [type(log).__name__ for log in logs]


def ceil_div(a: int, b: int) -> int:
    return -(-a // b)


def test_a_worker_earns_exactly_the_seconds_elapsed(payroll, token, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary)
    start = now()
    for seconds in (1, 1, 58, 3_600, DAY + 17, 13 * DAY + 5):
        boa.env.time_travel(seconds=seconds)
        assert payroll.earned(sid) == model_earned(salary, start, start, AMOUNT, now())
    with boa.env.prank(worker):
        paid = payroll.withdraw(sid)
    assert paid == model_earned(salary, start, start, AMOUNT, now())
    assert token.balanceOf(worker) == paid


def test_a_month_s_salary_is_never_more_than_the_salary(payroll, employer, worker, salary):
    # rate_for() rounds down, so 3,000 a month pays 2,999.999999 after exactly a month.
    sid = open_stream(payroll, employer, worker, salary)
    boa.env.time_travel(seconds=MONTH)
    assert payroll.earned(sid) == 3_000 * UNITS - 1


def test_rounding_never_builds_up(payroll, token, employer, salary):
    often, once = boa.env.generate_address(), boa.env.generate_address()
    a = open_stream(payroll, employer, often, salary)
    b = open_stream(payroll, employer, once, salary)
    start = now()
    for _ in range(97):
        boa.env.time_travel(seconds=1)
        with boa.env.prank(often):
            payroll.withdraw(a)
    with boa.env.prank(once):
        payroll.withdraw(b)
    expected = model_earned(salary, start, start, AMOUNT, start + 97)
    assert token.balanceOf(often) == token.balanceOf(once) == expected


def test_nothing_is_earned_before_the_cliff(payroll, token, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary, cliff=7 * DAY)
    start = now()
    assert payroll.streams(sid).cliff == start + 7 * DAY
    boa.env.time_travel(seconds=7 * DAY - 1)
    assert payroll.earned(sid) == 0
    with boa.env.prank(worker):
        assert payroll.withdraw(sid) == 0
    assert token.balanceOf(worker) == 0
    assert "Withdrawn" not in names(payroll.get_logs())
    # At the cliff, all that has accrued since the start is earned at once.
    boa.env.time_travel(seconds=1)
    assert payroll.earned(sid) == salary * 7 * DAY // SCALE


def test_a_stream_can_start_later(payroll, employer, worker, salary):
    start = now() + DAY
    sid = open_stream(payroll, employer, worker, salary, start=start, cliff=DAY)
    stream = payroll.streams(sid)
    assert (stream.start, stream.cliff) == (start, start + DAY)
    boa.env.time_travel(seconds=2 * DAY - 1)
    assert payroll.earned(sid) == 0
    boa.env.time_travel(seconds=1)
    assert payroll.earned(sid) == salary * DAY // SCALE


def test_a_start_of_now_or_0_starts_now(payroll, employer, worker, salary):
    a = open_stream(payroll, employer, worker, salary, start=0)
    b = open_stream(payroll, employer, worker, salary, start=now())
    assert payroll.streams(a).start == payroll.streams(b).start == now()


def test_cancelling_keeps_what_s_earned_for_the_worker_and_returns_the_rest(
    payroll, token, employer, worker, salary
):
    sid = open_stream(payroll, employer, worker, salary)
    start = now()
    boa.env.time_travel(seconds=3 * DAY)
    with boa.env.prank(worker):
        taken = payroll.withdraw(sid)
    boa.env.time_travel(seconds=7 * DAY + 3)
    earned = model_earned(salary, start, start, AMOUNT, now())
    before = token.balanceOf(employer)
    with boa.env.prank(employer):
        payroll.cancel(sid)
    ended = now()
    (log,) = [log for log in payroll.get_logs() if type(log).__name__ == "Cancelled"]
    assert (log.stream_id, log.earned, log.returned) == (sid, earned, AMOUNT - earned)
    assert token.balanceOf(employer) - before == AMOUNT - earned
    assert payroll.withdrawable(sid) == earned - taken
    # It stays the same however long the worker waits.
    boa.env.time_travel(seconds=90 * DAY)
    assert payroll.earned(sid) == earned
    with boa.env.prank(worker):
        assert payroll.withdraw(sid) == earned - taken
    assert token.balanceOf(worker) == earned
    assert token.balanceOf(payroll) == 0
    stream = payroll.streams(sid)
    assert (stream.cancelled, stream.ended, stream.funded) == (True, ended, earned)
    assert payroll.runs_out(sid) == ended


def test_cancelling_before_the_cliff_returns_everything(payroll, token, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary, cliff=MONTH)
    boa.env.time_travel(seconds=MONTH - 1)
    before = token.balanceOf(employer)
    with boa.env.prank(employer):
        payroll.cancel(sid)
    assert token.balanceOf(employer) - before == AMOUNT
    boa.env.time_travel(seconds=MONTH)
    assert payroll.earned(sid) == 0
    with boa.env.prank(worker):
        assert payroll.withdraw(sid) == 0


def test_cancelling_before_the_start_returns_everything(payroll, token, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary, start=now() + DAY)
    before = token.balanceOf(employer)
    with boa.env.prank(employer):
        payroll.cancel(sid)
    assert token.balanceOf(employer) - before == AMOUNT
    assert payroll.runs_out(sid) == now()


def test_cancelling_a_stream_that_ran_out_returns_nothing(payroll, token, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary, amount=100 * UNITS)
    boa.env.time_travel(seconds=MONTH)
    before = token.balanceOf(employer)
    with boa.env.prank(employer):
        payroll.cancel(sid)
    assert token.balanceOf(employer) == before
    assert "Transfer" not in names(payroll.get_logs())
    with boa.env.prank(worker):
        assert payroll.withdraw(sid) == 100 * UNITS


def test_a_stream_can_t_be_cancelled_twice(payroll, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary)
    with boa.env.prank(employer):
        payroll.cancel(sid)
        with boa.reverts("StreamingPayroll: the stream is already cancelled"):
            payroll.cancel(sid)


def test_a_worker_can_t_withdraw_more_than_is_funded(payroll, token, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary, amount=100 * UNITS)
    # A month accrues 3,000, but only 100 was paid in.
    boa.env.time_travel(seconds=MONTH)
    assert payroll.earned(sid) == 100 * UNITS
    with boa.env.prank(worker):
        assert payroll.withdraw(sid) == 100 * UNITS
        boa.env.time_travel(seconds=DAY)
        assert payroll.withdraw(sid) == 0
    assert token.balanceOf(worker) == 100 * UNITS
    assert token.balanceOf(payroll) == 0


def test_funds_last_until_runs_out_and_no_longer(payroll, employer, worker, salary):
    amount = 1_000 * UNITS
    sid = open_stream(payroll, employer, worker, salary, amount=amount)
    start = now()
    ends = payroll.runs_out(sid)
    assert ends == start + ceil_div(amount * SCALE, salary)
    boa.env.time_travel(seconds=ends - now() - 1)
    assert payroll.earned(sid) < amount
    boa.env.time_travel(seconds=1)
    assert payroll.earned(sid) == amount


def test_a_top_up_extends_the_stream(payroll, token, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary, amount=1_000 * UNITS)
    start = now()
    before = token.balanceOf(employer)
    with boa.env.prank(employer):
        payroll.top_up(sid, 500 * UNITS)
    (log,) = [log for log in payroll.get_logs() if type(log).__name__ == "ToppedUp"]
    assert (log.stream_id, log.amount, log.funded) == (sid, 500 * UNITS, 1_500 * UNITS)
    assert before - token.balanceOf(employer) == 500 * UNITS
    assert payroll.runs_out(sid) == start + ceil_div(1_500 * UNITS * SCALE, salary)
    # 1,500 lasts half a month at 3,000 a month.
    boa.env.time_travel(seconds=MONTH // 2 + 1)
    assert payroll.earned(sid) == 1_500 * UNITS


def test_a_top_up_after_running_dry_pays_what_s_owed_first(payroll, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary, amount=100 * UNITS)
    start = now()
    boa.env.time_travel(seconds=5 * DAY)
    with boa.env.prank(worker):
        assert payroll.withdraw(sid) == 100 * UNITS
    with boa.env.prank(employer):
        payroll.top_up(sid, 1_000 * UNITS)
    # Pay kept accruing while the stream was dry, so the worker is owed 400 more at once.
    owed = model_earned(salary, start, start, 1_100 * UNITS, now()) - 100 * UNITS
    assert payroll.withdrawable(sid) == owed
    assert owed == salary * 5 * DAY // SCALE - 100 * UNITS


def test_a_whole_payroll_is_topped_up_with_one_transfer(payroll, token, employer, salary):
    workers = [boa.env.generate_address() for _ in range(5)]
    ids = [open_stream(payroll, employer, w, salary, amount=100 * UNITS) for w in workers]
    amounts = [100 * UNITS * (i + 1) for i in range(5)]
    before = token.balanceOf(employer)
    with boa.env.prank(employer):
        payroll.top_up_many(ids, amounts)
    logs = payroll.get_logs()
    transfers = [log for log in logs if type(log).__name__ == "Transfer"]
    assert [(t.sender, t.receiver, t.value) for t in transfers] == [
        (employer, payroll.address, sum(amounts))
    ]
    topped = [(log.stream_id, log.amount) for log in logs if type(log).__name__ == "ToppedUp"]
    assert topped == list(zip(ids, amounts, strict=True))
    for sid, amount in zip(ids, amounts, strict=True):
        assert payroll.streams(sid).funded == 100 * UNITS + amount
    assert before - token.balanceOf(employer) == sum(amounts)


def test_a_batch_can_name_a_stream_twice(payroll, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary, amount=100 * UNITS)
    with boa.env.prank(employer):
        payroll.top_up_many([sid, sid], [1 * UNITS, 2 * UNITS])
    assert payroll.streams(sid).funded == 103 * UNITS


def test_a_batch_of_a_hundred_fits_and_more_doesn_t(payroll, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary)
    with boa.env.prank(employer):
        payroll.top_up_many([sid] * 100, [1] * 100)
    assert payroll.streams(sid).funded == AMOUNT + 100
    # Sent as raw calldata, a hundred goes through again, and the contract's own decoder refuses
    # a hundred and one.
    selector = function_signature_to_4byte_selector("top_up_many(uint256[],uint256[])")

    def batch(n: int) -> bytes:
        return selector + encode(["uint256[]", "uint256[]"], [[sid] * n, [1] * n])

    boa.env.raw_call(payroll.address, sender=employer, data=batch(100))
    assert payroll.streams(sid).funded == AMOUNT + 200
    with pytest.raises(Revert):
        boa.env.raw_call(payroll.address, sender=employer, data=batch(101))
    assert payroll.streams(sid).funded == AMOUNT + 200


def test_a_batch_with_someone_else_s_stream_changes_nothing(
    payroll, token, employer, worker, salary
):
    other = boa.env.generate_address()
    fund(token, payroll, other)
    mine = open_stream(payroll, employer, worker, salary)
    theirs = open_stream(payroll, other, worker, salary)
    before = token.balanceOf(employer)
    with boa.env.prank(employer), boa.reverts("StreamingPayroll: only the employer can top up"):
        payroll.top_up_many([mine, theirs], [UNITS, UNITS])
    assert payroll.streams(mine).funded == AMOUNT
    assert token.balanceOf(employer) == before


def test_a_batch_needs_an_amount_for_each_stream(payroll, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary)
    with boa.env.prank(employer):
        with boa.reverts("StreamingPayroll: a stream for each amount"):
            payroll.top_up_many([sid], [UNITS, UNITS])
        with boa.reverts("StreamingPayroll: a stream for each amount"):
            payroll.top_up_many([], [])


def test_a_cancelled_stream_can_t_be_topped_up(payroll, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary)
    with boa.env.prank(employer):
        payroll.cancel(sid)
        with boa.reverts("StreamingPayroll: the stream is cancelled"):
            payroll.top_up(sid, UNITS)
        with boa.reverts("StreamingPayroll: the stream is cancelled"):
            payroll.top_up_many([sid], [UNITS])


def test_a_top_up_must_add_something_and_not_too_much(payroll, token, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary)
    token.mint(employer, MAX_FUNDED)
    with boa.env.prank(employer):
        with boa.reverts("StreamingPayroll: nothing to add"):
            payroll.top_up(sid, 0)
        with boa.reverts("StreamingPayroll: that's more than a stream can hold"):
            payroll.top_up(sid, MAX_FUNDED - AMOUNT + 1)
        payroll.top_up(sid, MAX_FUNDED - AMOUNT)
    assert payroll.streams(sid).funded == MAX_FUNDED


def test_only_the_employer_can_cancel(payroll, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary)
    for someone in (worker, boa.env.generate_address()):
        with boa.env.prank(someone), boa.reverts("StreamingPayroll: only the employer can cancel"):
            payroll.cancel(sid)
    assert not payroll.streams(sid).cancelled


def test_only_the_employer_can_top_up(payroll, token, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary)
    stranger = boa.env.generate_address()
    fund(token, payroll, stranger)
    fund(token, payroll, worker)
    for someone in (worker, stranger):
        with boa.env.prank(someone), boa.reverts("StreamingPayroll: only the employer can top up"):
            payroll.top_up(sid, UNITS)


def test_only_the_worker_can_withdraw(payroll, token, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary)
    boa.env.time_travel(seconds=DAY)
    for someone in (employer, boa.env.generate_address()):
        with boa.env.prank(someone), boa.reverts("StreamingPayroll: only the worker can withdraw"):
            payroll.withdraw(sid)
    assert payroll.streams(sid).withdrawn == 0


def test_a_stream_that_doesn_t_exist(payroll, employer, worker):
    with boa.env.prank(employer):
        with boa.reverts("StreamingPayroll: only the employer can cancel"):
            payroll.cancel(1)
        with boa.reverts("StreamingPayroll: only the employer can top up"):
            payroll.top_up(1, UNITS)
    with boa.env.prank(worker), boa.reverts("StreamingPayroll: only the worker can withdraw"):
        payroll.withdraw(1)
    assert (payroll.earned(1), payroll.withdrawable(1), payroll.runs_out(1)) == (0, 0, 0)


@pytest.mark.parametrize(
    ("change", "reason"),
    [
        ({"worker": "0x0000000000000000000000000000000000000000"}, "no worker to pay"),
        ({"worker": "payroll"}, "no worker to pay"),
        ({"rate": 0}, "the rate is zero"),
        ({"amount": 0}, "a stream needs funds"),
        ({"amount": MAX_FUNDED + 1}, "that's more than a stream can hold"),
        ({"start": "past"}, "the start is in the past"),
        ({"start": MAX_TIME + 1}, "the start or cliff is too far off"),
        ({"cliff": MAX_TIME + 1}, "the start or cliff is too far off"),
    ],
)
def test_opening_refuses(payroll, token, employer, worker, salary, change, reason):
    token.mint(employer, MAX_FUNDED + 1)
    args = {"worker": worker, "rate": salary, "start": 0, "cliff": 0, "amount": AMOUNT}
    args.update(change)
    if args["worker"] == "payroll":
        args["worker"] = payroll.address
    if args["start"] == "past":
        args["start"] = now() - 1
    with boa.env.prank(employer), boa.reverts(f"StreamingPayroll: {reason}"):
        payroll.open(*args.values())
    assert payroll.count() == 0


def test_the_latest_start_and_the_longest_cliff(payroll, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary, start=MAX_TIME, cliff=MAX_TIME)
    stream = payroll.streams(sid)
    assert (stream.start, stream.cliff) == (MAX_TIME, 2 * MAX_TIME)
    assert payroll.runs_out(sid) == MAX_TIME + ceil_div(AMOUNT * SCALE, salary)


def test_opening_records_the_stream_and_takes_the_funds(payroll, token, employer, worker, salary):
    before = token.balanceOf(employer)
    sid = open_stream(payroll, employer, worker, salary, cliff=DAY)
    logs = payroll.get_logs()
    assert (sid, payroll.count()) == (1, 1)
    assert names(logs) == ["Opened", "Transfer"]
    opened = logs[0]
    assert (opened.stream_id, opened.employer, opened.worker) == (sid, employer, worker)
    assert (opened.rate, opened.start, opened.cliff, opened.amount) == (
        salary,
        now(),
        now() + DAY,
        AMOUNT,
    )
    stream = payroll.streams(sid)
    assert (stream.employer, stream.worker, stream.rate, stream.funded, stream.withdrawn) == (
        employer,
        worker,
        salary,
        AMOUNT,
        0,
    )
    assert before - token.balanceOf(employer) == AMOUNT
    assert token.balanceOf(payroll) == AMOUNT
    assert open_stream(payroll, employer, worker, salary) == 2


def test_a_withdrawal_is_logged(payroll, employer, worker, salary):
    sid = open_stream(payroll, employer, worker, salary)
    boa.env.time_travel(seconds=DAY)
    with boa.env.prank(worker):
        paid = payroll.withdraw(sid)
    logs = payroll.get_logs()
    assert names(logs) == ["Withdrawn", "Transfer"]
    assert (logs[0].stream_id, logs[0].worker, logs[0].amount) == (sid, worker, paid)
    assert (logs[1].sender, logs[1].receiver, logs[1].value) == (payroll.address, worker, paid)


def test_streams_are_kept_apart(payroll, token, employer, salary):
    other = boa.env.generate_address()
    fund(token, payroll, other)
    a, b = boa.env.generate_address(), boa.env.generate_address()
    first = open_stream(payroll, employer, a, salary)
    second = open_stream(payroll, other, b, 2 * salary)
    boa.env.time_travel(seconds=DAY)
    with boa.env.prank(employer):
        payroll.cancel(first)
    boa.env.time_travel(seconds=DAY)
    assert payroll.earned(first) == salary * DAY // SCALE
    assert payroll.earned(second) == 2 * salary * 2 * DAY // SCALE
    held = token.balanceOf(payroll)
    assert held == sum(
        payroll.streams(s).funded - payroll.streams(s).withdrawn for s in (first, second)
    )


def test_rate_for_rounds_down_and_needs_time(payroll):
    assert payroll.rate_for(1, 3) == SCALE // 3
    assert payroll.rate_for(3_000 * UNITS, MONTH) == 3_000 * UNITS * SCALE // MONTH
    with boa.reverts("StreamingPayroll: no time to pay it in"):
        payroll.rate_for(1, 0)


def test_the_token_must_be_a_contract(token):
    with boa.reverts("StreamingPayroll: the token isn't a contract"):
        deployer(PAYROLL).deploy(boa.env.generate_address())
    assert deploy_payroll(token).TOKEN() == token.address
