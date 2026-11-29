"""Properties of the guard over random answers, with Hypothesis: every price it takes is the
answer scaled exactly to eighteen decimals, within its bounds and age, and it refuses the rest."""

import boa
import pytest
from conftest import NO_BOUND, OK, OUT_OF_BOUNDS, STALE, deploy_guard, mock_feed, now
from hypothesis import given, settings
from hypothesis import strategies as st


@pytest.fixture(scope="module")
def setup():
    """One guard for each decimals value, sharing a sequencer up for a day."""
    sequencer = mock_feed(0)
    sequencer.set_answer(0, now() - 86400)
    feeds = [mock_feed(d) for d in range(19)]
    return sequencer, feeds


@settings(max_examples=200, deadline=None)
@given(
    decimals=st.integers(0, 18),
    answer=st.integers(1, 2**255 - 1),
    low=st.integers(1, 2**256 - 1),
    high=st.integers(1, 2**256 - 1),
)
def test_a_price_is_the_answer_scaled_exactly_within_its_bounds(setup, decimals, answer, low, high):
    sequencer, feeds = setup
    low, high = min(low, high), max(low, high)
    with boa.env.anchor():
        feed = feeds[decimals]
        feed.set_answer(answer, now())
        guard = deploy_guard(feed, sequencer, min_price=low, max_price=high)
        scaled = answer * 10 ** (18 - decimals)
        if low <= scaled <= high:
            assert guard.check() == (scaled, OK)
        else:
            assert guard.check() == (0, OUT_OF_BOUNDS)


@settings(max_examples=200, deadline=None)
@given(age=st.integers(0, 10**7), max_age=st.integers(1, 10**7))
def test_an_answer_is_taken_only_within_its_age(setup, age, max_age):
    sequencer, feeds = setup
    with boa.env.anchor():
        feed = feeds[8]
        feed.set_answer(100000000, now() - age)
        guard = deploy_guard(feed, sequencer, max_age=max_age, max_price=NO_BOUND)
        assert guard.check() == ((10**18, OK) if age <= max_age else (0, STALE))
