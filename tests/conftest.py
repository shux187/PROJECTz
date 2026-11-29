"""Fixtures for the guard's tests: a mock price feed, a mock sequencer uptime feed, and hostile
feeds that answer data a real feed never would, all on titanoboa's local EVM."""

import functools

import boa
import pytest

# Chainlink's ETH/USD feed answers with 8 decimals and a heartbeat of an hour. Its advice for an
# L2's sequencer is a grace period of an hour after it comes back.
HEARTBEAT = 3600
GRACE = 3600
NO_BOUND = 2**256 - 1
EMPTY = "0x0000000000000000000000000000000000000000"

# Why the guard refuses a price, as check() reports it.
OK = 0
FEED_FAILED = 1
DECIMALS_FAILED = 2
UNFINISHED = 3
NOT_POSITIVE = 4
FROM_THE_FUTURE = 5
STALE = 6
OUT_OF_BOUNDS = 7
SEQUENCER_FAILED = 8
SEQUENCER_DOWN = 9
GRACE_PERIOD = 10

# The reason price() gives for each.
REASONS = {
    FEED_FAILED: "StalePriceGuard: the feed failed",
    DECIMALS_FAILED: "StalePriceGuard: the feed's decimals failed, or are over 18",
    UNFINISHED: "StalePriceGuard: the round isn't finished",
    NOT_POSITIVE: "StalePriceGuard: the answer isn't positive",
    FROM_THE_FUTURE: "StalePriceGuard: the answer is from the future",
    STALE: "StalePriceGuard: the answer is stale",
    OUT_OF_BOUNDS: "StalePriceGuard: the price is out of bounds",
    SEQUENCER_FAILED: "StalePriceGuard: the sequencer feed failed",
    SEQUENCER_DOWN: "StalePriceGuard: the sequencer is down",
    GRACE_PERIOD: "StalePriceGuard: the sequencer is in its grace period",
}

# Feeds that answer what Vyper's MockFeed can't, as a selector doesn't depend on what a function
# returns: too little data, a round too wide for a uint80, decimals too wide for a uint8, and a
# feed that spends all the gas it's given.
SHORT_FEED = """
@external
@view
def decimals() -> uint8:
    return 8

@external
@view
def latestRoundData() -> (uint256, int256):
    return 1, 100000000
"""

WIDE_ROUND_FEED = """
@external
@view
def decimals() -> uint8:
    return 8

@external
@view
def latestRoundData() -> (uint256, int256, uint256, uint256, uint256):
    return max_value(uint256), 100000000, block.timestamp, block.timestamp, max_value(uint256)
"""

WIDE_DECIMALS_FEED = """
@external
@view
def decimals() -> uint256:
    return 256

@external
@view
def latestRoundData() -> (uint80, int256, uint256, uint256, uint80):
    return 1, 100000000, block.timestamp, block.timestamp, 1
"""

GREEDY_FEED = """
@external
@view
def decimals() -> uint8:
    return 8

@external
@view
def latestRoundData() -> (uint80, int256, uint256, uint256, uint80):
    x: bytes32 = empty(bytes32)
    for i: uint256 in range(100000000):
        x = keccak256(x)
    return 1, 100000000, block.timestamp, block.timestamp, 1
"""

# Answers that are too long: a sixth word after the round's five, and a second after the decimals.
LONG_ROUND_FEED = """
@external
@view
def decimals() -> uint8:
    return 8

@external
@view
def latestRoundData() -> (uint80, int256, uint256, uint256, uint80, uint256):
    return 1, 100000000, block.timestamp, block.timestamp, 1, 0
"""

LONG_DECIMALS_FEED = """
@external
@view
def decimals() -> (uint8, uint256):
    return 8, 0

@external
@view
def latestRoundData() -> (uint80, int256, uint256, uint256, uint80):
    return 1, 100000000, block.timestamp, block.timestamp, 1
"""

# A decimals() that answers nothing at all.
SILENT_DECIMALS_FEED = """
@external
@view
def decimals():
    pass

@external
@view
def latestRoundData() -> (uint80, int256, uint256, uint256, uint80):
    return 1, 100000000, block.timestamp, block.timestamp, 1
"""

# A feed whose rounds are whole words, so they can be set past a uint80, each on its own. It
# answers 1.00000000, updated at the time it's given.
WIDE_FEED = """
round_id: public(uint256)
answered_in: public(uint256)
updated_at: public(uint256)

@external
def set(round_id: uint256, answered_in: uint256, updated_at: uint256):
    self.round_id = round_id
    self.answered_in = answered_in
    self.updated_at = updated_at

@external
@view
def decimals() -> uint8:
    return 8

@external
@view
def latestRoundData() -> (uint256, int256, uint256, uint256, uint256):
    return self.round_id, 100000000, self.updated_at, self.updated_at, self.answered_in
"""

# The widest a uint80 can be.
MAX_UINT80 = 2**80 - 1


def now() -> int:
    """The local EVM's block time."""
    return boa.env.evm.patch.timestamp


@functools.cache
def deployer(path: str):
    """A contract compiled once, to deploy as often as the tests need."""
    return boa.load_partial(path)


def mock_feed(decimals: int = 8):
    return deployer("contracts/MockFeed.vy").deploy(decimals)


def deploy_guard(
    feed, sequencer=None, max_age=HEARTBEAT, grace=GRACE, min_price=1, max_price=NO_BOUND
):
    sequencer_address = sequencer.address if sequencer is not None else EMPTY
    return deployer("contracts/StalePriceGuard.vy").deploy(
        feed.address,
        max_age,
        sequencer_address,
        grace,
        min_price,
        max_price,
    )


@pytest.fixture
def feed():
    """An ETH/USD-like feed of 8 decimals, answering 2,000.12345678 just now."""
    f = mock_feed(8)
    f.set_answer(2000_12345678, now())
    return f


@pytest.fixture
def sequencer():
    """An L2's sequencer uptime feed, up for two grace periods."""
    s = mock_feed(0)
    s.set_answer(0, now() - 2 * GRACE)
    return s


@pytest.fixture
def guard(feed, sequencer):
    return deploy_guard(feed, sequencer)
