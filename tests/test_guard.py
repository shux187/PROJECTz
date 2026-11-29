"""The guard against a mock feed, each way a feed's answer can be wrong, and an L2's sequencer."""

import boa
import pytest
from conftest import (
    DECIMALS_FAILED,
    EMPTY,
    FEED_FAILED,
    FROM_THE_FUTURE,
    GRACE,
    GRACE_PERIOD,
    GREEDY_FEED,
    HEARTBEAT,
    NOT_POSITIVE,
    OK,
    OUT_OF_BOUNDS,
    REASONS,
    SEQUENCER_DOWN,
    SEQUENCER_FAILED,
    SHORT_FEED,
    STALE,
    UNFINISHED,
    WIDE_DECIMALS_FEED,
    WIDE_ROUND_FEED,
    deploy_guard,
    deployer,
    mock_feed,
    now,
)

PRICE = 2000_12345678 * 10**10  # 2,000.12345678, with eighteen decimals


def refused(guard, status: int) -> None:
    """The guard refuses, for status, in all three of its ways of answering."""
    assert guard.check() == (0, status)
    assert guard.try_price() == (False, 0)
    with boa.reverts(REASONS[status]):
        guard.price()


def test_a_fresh_answer_is_returned_with_eighteen_decimals(guard):
    assert guard.price() == PRICE
    assert guard.try_price() == (True, PRICE)
    assert guard.check() == (PRICE, OK)
    assert guard.sequencer_is_up()


def test_a_stale_answer_is_refused(guard, feed):
    # An answer exactly the maximum age old is still taken, and a second older isn't.
    feed.set_answer(2000_12345678, now() - HEARTBEAT)
    assert guard.price() == PRICE
    feed.set_answer(2000_12345678, now() - HEARTBEAT - 1)
    refused(guard, STALE)
    # And one fresh goes stale as time passes.
    feed.set_answer(2000_12345678, now())
    boa.env.time_travel(seconds=HEARTBEAT + 1)
    refused(guard, STALE)


def test_an_answer_from_the_future_is_refused(guard, feed):
    feed.set_answer(2000_12345678, now() + 1)
    refused(guard, FROM_THE_FUTURE)


@pytest.mark.parametrize("answer", [0, -1, -(2**255)])
def test_a_zero_or_negative_answer_is_refused(guard, feed, answer):
    feed.set_answer(answer, now())
    refused(guard, NOT_POSITIVE)


def test_an_unfinished_round_is_refused(guard, feed):
    # A round that hasn't been updated yet.
    feed.set_answer(2000_12345678, 0)
    refused(guard, UNFINISHED)
    # An answer carried over from an earlier round.
    feed.set_answer(2000_12345678, now())
    feed.set_round(7, 6, now())
    refused(guard, UNFINISHED)
    feed.set_round(7, 7, now())
    assert guard.price() == PRICE


def test_a_feed_that_reverts_is_handled(guard, feed):
    feed.set_mode(1)
    refused(guard, FEED_FAILED)
    feed.set_mode(2)
    refused(guard, DECIMALS_FAILED)
    feed.set_mode(0)
    assert guard.price() == PRICE


@pytest.mark.parametrize(
    ("source", "status"),
    [
        (SHORT_FEED, FEED_FAILED),
        (WIDE_ROUND_FEED, FEED_FAILED),
        (WIDE_DECIMALS_FEED, DECIMALS_FAILED),
    ],
)
def test_a_feed_that_answers_malformed_data_is_handled(sequencer, source, status):
    refused(deploy_guard(boa.loads(source), sequencer), status)


def test_decimals_over_eighteen_are_refused(sequencer):
    f = mock_feed(19)
    f.set_answer(1, now())
    refused(deploy_guard(f, sequencer), DECIMALS_FAILED)


def test_a_feed_that_spends_all_its_gas_is_handled(sequencer):
    # It's given all but a 64th of what's left, and the guard still answers with the rest.
    guard = deploy_guard(boa.loads(GREEDY_FEED), sequencer)
    assert guard.try_price(gas=2_000_000) == (False, 0)
    assert guard.check(gas=2_000_000) == (0, FEED_FAILED)


def test_a_price_is_refused_while_the_sequencer_is_down(guard, sequencer):
    sequencer.set_answer(1, now() - 10 * GRACE)
    refused(guard, SEQUENCER_DOWN)
    assert not guard.sequencer_is_up()


def test_a_price_is_refused_until_the_grace_period_ends(guard, feed, sequencer):
    # Back up just now: refused for the grace period, its last second included.
    sequencer.set_answer(0, now())
    refused(guard, GRACE_PERIOD)
    boa.env.time_travel(seconds=GRACE)
    feed.set_answer(2000_12345678, now())
    refused(guard, GRACE_PERIOD)
    assert not guard.sequencer_is_up()
    boa.env.time_travel(seconds=1)
    feed.set_answer(2000_12345678, now())
    assert guard.price() == PRICE
    assert guard.sequencer_is_up()


@pytest.mark.parametrize(
    ("answer", "started_at"),
    [
        (0, 0),  # a feed not yet initialised, as on Arbitrum
        (2, -2 * GRACE),  # neither up nor down
        (-1, -2 * GRACE),
        (0, 60),  # a change in the future
    ],
)
def test_a_sequencer_feed_that_fails_is_handled(guard, sequencer, answer, started_at):
    sequencer.set_answer(answer, 0)
    sequencer.set_round(1, 1, 0 if started_at == 0 else now() + started_at)
    refused(guard, SEQUENCER_FAILED)
    assert not guard.sequencer_is_up()


def test_a_sequencer_feed_that_reverts_is_handled(guard, sequencer):
    sequencer.set_mode(1)
    refused(guard, SEQUENCER_FAILED)


def test_without_a_sequencer_no_sequencer_is_checked(feed):
    guard = deploy_guard(feed)
    assert guard.SEQUENCER() == EMPTY
    assert guard.sequencer_is_up()
    assert guard.price() == PRICE


@pytest.mark.parametrize("decimals", range(19))
def test_every_decimals_value_from_0_to_18_scales_exactly(sequencer, decimals):
    f = mock_feed(decimals)
    f.set_answer(123456789, now())
    assert deploy_guard(f, sequencer).price() == 123456789 * 10 ** (18 - decimals)


def test_the_decimals_are_read_each_time(guard, feed):
    # A feed whose aggregator changes can change its decimals, so they aren't kept.
    feed.set_decimals(6)
    assert guard.price() == 2000_12345678 * 10**12
    feed.set_decimals(19)
    refused(guard, DECIMALS_FAILED)


def test_a_price_out_of_bounds_is_refused(feed, sequencer):
    guard = deploy_guard(feed, sequencer, min_price=PRICE, max_price=PRICE)
    assert guard.price() == PRICE
    feed.set_answer(2000_12345677, now())
    refused(guard, OUT_OF_BOUNDS)
    feed.set_answer(2000_12345679, now())
    refused(guard, OUT_OF_BOUNDS)


def test_a_huge_answer_is_out_of_bounds_and_never_overflows(sequencer):
    # Scaling the largest answer to eighteen decimals would overflow, so it's out of bounds.
    f = mock_feed(0)
    f.set_answer(2**255 - 1, now())
    refused(deploy_guard(f, sequencer), OUT_OF_BOUNDS)


def test_a_bad_set_up_is_refused(feed, sequencer):
    no_code = "0x00000000000000000000000000000000000000AB"
    for kwargs, reason in [
        ({"max_age": 0}, "an answer must be allowed some age"),
        ({"min_price": 0}, "the bounds are empty"),
        ({"min_price": 2, "max_price": 1}, "the bounds are empty"),
    ]:
        with boa.reverts("StalePriceGuard: " + reason):
            deploy_guard(feed, sequencer, **kwargs)
    with boa.reverts("StalePriceGuard: the feed isn't a contract"):
        deployer("contracts/StalePriceGuard.vy").deploy(no_code, HEARTBEAT, EMPTY, GRACE, 1, 1)
    with boa.reverts("StalePriceGuard: the sequencer feed isn't a contract"):
        deployer("contracts/StalePriceGuard.vy").deploy(
            feed.address, HEARTBEAT, no_code, GRACE, 1, 1
        )


def test_the_set_up_can_be_read(guard, feed, sequencer):
    assert (guard.FEED(), guard.MAX_AGE(), guard.SEQUENCER(), guard.GRACE()) == (
        feed.address,
        HEARTBEAT,
        sequencer.address,
        GRACE,
    )
    assert (guard.MIN_PRICE(), guard.MAX_PRICE()) == (1, 2**256 - 1)
