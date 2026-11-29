# pragma version ==0.4.3
"""
@title MockFeed
@license MIT
@notice A feed for tests, whose every field can be set, and which can revert. It answers
        Chainlink's AggregatorV3Interface, and serves as a sequencer uptime feed too, where an
        answer of 0 means up and 1 down. Feeds that answer malformed data are in the tests, as
        Vyper can only answer what a function declares. Only for tests: anyone can set it.
"""

# What latestRoundData answers.
round_id: public(uint80)
answer: public(int256)
started_at: public(uint256)
updated_at: public(uint256)
answered_in_round: public(uint80)
feed_decimals: uint8

# How the feed fails, if it does.
MODE_OK: constant(uint8) = 0
MODE_REVERT: constant(uint8) = 1
MODE_DECIMALS_REVERT: constant(uint8) = 2
mode: public(uint8)


@deploy
def __init__(decimals_: uint8):
    self.feed_decimals = decimals_


@external
def set_answer(answer: int256, updated_at: uint256):
    """
    @notice Sets what the feed answers, and when it says it did, in a new round that started then.
    """
    self.round_id += 1
    self.answered_in_round = self.round_id
    self.answer = answer
    self.started_at = updated_at
    self.updated_at = updated_at


@external
def set_round(round_id: uint80, answered_in: uint80, started_at: uint256):
    """
    @notice Sets the feed's round, the round its answer was computed in, and when it started.
    """
    self.round_id = round_id
    self.answered_in_round = answered_in
    self.started_at = started_at


@external
def set_decimals(decimals_: uint8):
    """
    @notice Sets the feed's decimals.
    """
    self.feed_decimals = decimals_


@external
def set_mode(mode_: uint8):
    """
    @notice Makes the feed fail: 1 makes latestRoundData() revert, and 2 decimals(). 0 makes it
            answer normally.
    """
    self.mode = mode_


@external
@view
def decimals() -> uint8:
    """
    @notice The feed's decimals, or a failure.
    """
    if self.mode == MODE_DECIMALS_REVERT:
        raise "MockFeed: no decimals"
    return self.feed_decimals


@external
@view
def latestRoundData() -> (uint80, int256, uint256, uint256, uint80):
    """
    @notice The latest round, as a Chainlink feed answers it, or a failure.
    """
    if self.mode == MODE_REVERT:
        raise "MockFeed: failing"
    return self.round_id, self.answer, self.started_at, self.updated_at, self.answered_in_round
