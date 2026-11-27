"""What the tests will cover. Each is skipped until it's built."""

import pytest


@pytest.mark.skip(reason="not built yet")
def test_a_worker_earns_exactly_the_seconds_elapsed() -> None:
    """A worker earns exactly the seconds elapsed."""


@pytest.mark.skip(reason="not built yet")
def test_nothing_is_earned_before_the_cliff() -> None:
    """Nothing is earned before the cliff."""


@pytest.mark.skip(reason="not built yet")
def test_cancelling_pays_what_s_earned_and_returns_the_rest() -> None:
    """Cancelling pays what's earned and returns the rest."""


@pytest.mark.skip(reason="not built yet")
def test_a_worker_can_t_withdraw_more_than_is_funded() -> None:
    """A worker can't withdraw more than is funded."""


@pytest.mark.skip(reason="not built yet")
def test_a_top_up_extends_the_stream() -> None:
    """A top up extends the stream."""


@pytest.mark.skip(reason="not built yet")
def test_only_the_employer_can_cancel() -> None:
    """Only the employer can cancel."""


@pytest.mark.skip(reason="not built yet")
def test_tokens_held_always_cover_what_s_earned_and_unspent() -> None:
    """Tokens held always cover what's earned and unspent."""
