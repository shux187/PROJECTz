"""What the tests will cover. Each is skipped until it's built."""

import pytest


@pytest.mark.skip(reason="not built yet")
def test_a_fresh_answer_is_returned_with_eighteen_decimals() -> None:
    """A fresh answer is returned with eighteen decimals."""


@pytest.mark.skip(reason="not built yet")
def test_a_stale_answer_is_refused() -> None:
    """A stale answer is refused."""


@pytest.mark.skip(reason="not built yet")
def test_a_zero_or_negative_answer_is_refused() -> None:
    """A zero or negative answer is refused."""


@pytest.mark.skip(reason="not built yet")
def test_an_unfinished_round_is_refused() -> None:
    """An unfinished round is refused."""


@pytest.mark.skip(reason="not built yet")
def test_a_feed_that_reverts_is_handled() -> None:
    """A feed that reverts is handled."""


@pytest.mark.skip(reason="not built yet")
def test_a_price_is_refused_while_the_sequencer_is_down() -> None:
    """A price is refused while the sequencer is down."""


@pytest.mark.skip(reason="not built yet")
def test_a_price_is_refused_until_the_grace_period_ends() -> None:
    """A price is refused until the grace period ends."""


@pytest.mark.skip(reason="not built yet")
def test_every_decimals_value_from_0_to_18_scales_exactly() -> None:
    """Every decimals value from 0 to 18 scales exactly."""
