# pragma version ~=0.4.3
"""
@title MockFeed
@license MIT
@notice A feed for tests, whose every field can be set.
@dev A skeleton: every function reverts until it's built.
"""


@external
def set_answer(answer: int256, updated_at: uint256):
    """
    @notice Sets what the feed answers, and when it says it did.
    """
    raise "not built yet"


@external
def set_round(round_id: uint80, answered_in: uint80):
    """
    @notice Sets the feed's rounds.
    """
    raise "not built yet"


@external
def set_failing(failing: bool):
    """
    @notice Makes the feed revert.
    """
    raise "not built yet"
