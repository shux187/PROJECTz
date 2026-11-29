"""Hostile feeds in each of the guard's two places, answers of the wrong length, the edges of a
uint80 round, and which refusal wins when an answer is wrong in several ways at once."""

import boa
import pytest
from conftest import (
    DECIMALS_FAILED,
    FEED_FAILED,
    FROM_THE_FUTURE,
    GRACE,
    GREEDY_FEED,
    HEARTBEAT,
    LONG_DECIMALS_FEED,
    LONG_ROUND_FEED,
    MAX_UINT80,
    NOT_POSITIVE,
    OK,
    OUT_OF_BOUNDS,
    REASONS,
    SEQUENCER_DOWN,
    SEQUENCER_FAILED,
    SHORT_FEED,
    SILENT_DECIMALS_FEED,
    STALE,
    UNFINISHED,
    WIDE_FEED,
    WIDE_ROUND_FEED,
    deploy_guard,
    mock_feed,
    now,
)


def refused(guard, status: int) -> None:
    """The guard refuses, for status, in all three of its ways of answering."""
    assert guard.check() == (0, status)
    assert guard.try_price() == (False, 0)
    with boa.reverts(REASONS[status]):
        guard.price()


@pytest.mark.parametrize(
    "source", [SHORT_FEED, WIDE_ROUND_FEED, LONG_ROUND_FEED], ids=["short", "wide", "long"]
)
def test_a_sequencer_feed_that_answers_malformed_data_is_handled(feed, source):
    guard = deploy_guard(feed, boa.loads(source))
    refused(guard, SEQUENCER_FAILED)
    assert not guard.sequencer_is_up()


def test_a_sequencer_feed_that_spends_all_its_gas_is_handled(feed):
    guard = deploy_guard(feed, boa.loads(GREEDY_FEED))
    assert guard.check(gas=2_000_000) == (0, SEQUENCER_FAILED)
    assert guard.try_price(gas=2_000_000) == (False, 0)
    assert not guard.sequencer_is_up(gas=2_000_000)


def test_a_round_that_is_too_long_is_refused(sequencer):
    refused(deploy_guard(boa.loads(LONG_ROUND_FEED), sequencer), FEED_FAILED)


@pytest.mark.parametrize(
    "source", [LONG_DECIMALS_FEED, SILENT_DECIMALS_FEED], ids=["two words", "nothing"]
)
def test_decimals_of_the_wrong_length_are_refused(sequencer, source):
    refused(deploy_guard(boa.loads(source), sequencer), DECIMALS_FAILED)


@pytest.mark.parametrize(
    ("round_id", "answered_in", "status"),
    [
        (MAX_UINT80, MAX_UINT80, OK),  # the widest a uint80 can be, in both
        (MAX_UINT80 + 1, MAX_UINT80 + 1, FEED_FAILED),
        (5, MAX_UINT80 + 1, FEED_FAILED),  # too wide in the answer's round only
        (MAX_UINT80 + 1, 5, FEED_FAILED),  # in the round only
        (2**256 - 1, 2**256 - 1, FEED_FAILED),
    ],
)
def test_the_edges_of_a_uint80_round(sequencer, round_id, answered_in, status):
    wide = boa.loads(WIDE_FEED)
    wide.set(round_id, answered_in, now())
    guard = deploy_guard(wide, sequencer)
    if status == OK:
        assert guard.check() == (10**18, OK)
    else:
        refused(guard, status)


# Which refusal wins, in the guard's order: the sequencer, then the feed's decimals, its round,
# whether the round finished, the answer's sign, whether it's from the future, its age, and the
# bounds. Each case is wrong in the way named first, and in every way after it in the list too.
ORDER = [
    "sequencer down",
    "decimals",
    "feed fails",
    "unfinished",
    "not positive",
    "future",
    "stale",
    "out of bounds",
]
STATUS_OF = {
    "sequencer down": SEQUENCER_DOWN,
    "decimals": DECIMALS_FAILED,
    "feed fails": FEED_FAILED,
    "unfinished": UNFINISHED,
    "not positive": NOT_POSITIVE,
    "future": FROM_THE_FUTURE,
    "stale": STALE,
    "out of bounds": OUT_OF_BOUNDS,
}


@pytest.mark.parametrize("first", range(len(ORDER)), ids=ORDER)
def test_the_first_refusal_in_order_wins(first):
    wrong = set(ORDER[first:])
    t = now()
    sequencer = mock_feed(0)
    sequencer.set_answer(1 if "sequencer down" in wrong else 0, t - 2 * GRACE)
    feed = mock_feed(19 if "decimals" in wrong else 8)
    # An answer of 0 isn't positive, and one of 2,000,000,000 dollars is out of bounds. An answer
    # can't be from the future and stale too, so one from the future stands for both.
    answer = 0 if "not positive" in wrong else 2_000_000_000_00000000
    if "future" in wrong:
        updated = t + 60
    elif "stale" in wrong:
        updated = t - HEARTBEAT - 1
    else:
        updated = t
    feed.set_answer(answer, updated)
    if "unfinished" in wrong:
        feed.set_round(9, 8, updated)
    if "feed fails" in wrong:
        feed.set_mode(1)
    guard = deploy_guard(feed, sequencer, min_price=10**18, max_price=10**24)
    refused(guard, STATUS_OF[ORDER[first]])
