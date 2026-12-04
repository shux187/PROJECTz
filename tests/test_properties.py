"""Properties of the guard over random answers, with Hypothesis: every price it takes is the
answer scaled exactly to eighteen decimals, within its bounds and age, and it refuses the rest.
Each property's random cases are drawn so both of its outcomes are common, and the module fails
unless each outcome of each property that ran came up."""

import boa
import pytest
from conftest import NO_BOUND, OK, OUT_OF_BOUNDS, STALE, deploy_guard, mock_feed, now
from hypothesis import event, given, settings
from hypothesis import strategies as st

# How often each property's outcomes came up, checked when the module's tests are done. A property
# that didn't run, as when tests are picked with -k, has no outcomes and isn't checked.
SEEN = {
    "bounds": {"taken": 0, "out of bounds": 0},
    "age": {"fresh": 0, "stale": 0},
}


@pytest.fixture(scope="module")
def setup():
    """One guard for each decimals value, sharing a sequencer up for a day."""
    sequencer = mock_feed(0)
    sequencer.set_answer(0, now() - 86400)
    feeds = [mock_feed(d) for d in range(19)]
    yield sequencer, feeds
    missing = [
        outcome
        for outcomes in SEEN.values()
        if any(outcomes.values())
        for outcome, count in outcomes.items()
        if count == 0
    ]
    assert not missing, f"no random case came out as {missing}"


@settings(max_examples=200, deadline=None)
@given(decimals=st.integers(0, 18), answer=st.integers(1, 2**255 - 1), data=st.data())
def test_a_price_is_the_answer_scaled_exactly_within_its_bounds(setup, decimals, answer, data):
    sequencer, feeds = setup
    scaled = answer * 10 ** (18 - decimals)
    # Each bound falls at or below the price, or above it, as often as not, so the price is within
    # them about half the time. A price past the largest word is always out of bounds.
    top = 2**256 - 1
    at_or_below = st.integers(1, min(scaled, top))
    above = st.integers(min(scaled + 1, top), top)
    first = data.draw(st.one_of(at_or_below, above), label="one bound")
    second = data.draw(st.one_of(at_or_below, above), label="the other")
    low, high = min(first, second), max(first, second)
    with boa.env.anchor():
        feed = feeds[decimals]
        feed.set_answer(answer, now())
        guard = deploy_guard(feed, sequencer, min_price=low, max_price=high)
        if low <= scaled <= high:
            SEEN["bounds"]["taken"] += 1
            event("taken")
            assert guard.check() == (scaled, OK)
        else:
            SEEN["bounds"]["out of bounds"] += 1
            event("out of bounds")
            assert guard.check() == (0, OUT_OF_BOUNDS)


@settings(max_examples=200, deadline=None)
@given(age=st.integers(0, 10**7), max_age=st.integers(1, 10**7))
def test_an_answer_is_taken_only_within_its_age(setup, age, max_age):
    sequencer, feeds = setup
    with boa.env.anchor():
        feed = feeds[8]
        feed.set_answer(100000000, now() - age)
        guard = deploy_guard(feed, sequencer, max_age=max_age, max_price=NO_BOUND)
        fresh = age <= max_age
        SEEN["age"]["fresh" if fresh else "stale"] += 1
        event("fresh" if fresh else "stale")
        assert guard.check() == ((10**18, OK) if fresh else (0, STALE))
