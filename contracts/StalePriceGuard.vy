# pragma version ~=0.4.3
"""
@title StalePriceGuard
@license MIT
@notice A consumer that answers only with a price it can stand behind.
@dev A skeleton: every function reverts until it's built.
"""

interface Feed:
    def decimals() -> uint8: view
    def latestRoundData() -> (uint80, int256, uint256, uint256, uint80): view

feed: public(address)
max_age: public(uint256)

@deploy
def __init__(feed_: address, max_age_: uint256, sequencer: address, grace: uint256):
    """
    @notice Sets the feed, how old an answer may be, and the sequencer's feed.
    """
    raise "not built yet"


@external
@view
def price() -> uint256:
    """
    @notice The latest price, with eighteen decimals, or a revert saying why not.
    """
    raise "not built yet"


@external
@view
def try_price() -> (bool, uint256):
    """
    @notice The latest price, or false instead of a revert.
    """
    raise "not built yet"


@external
@view
def sequencer_is_up() -> bool:
    """
    @notice Whether the L2's sequencer has been up for the grace period.
    """
    raise "not built yet"
