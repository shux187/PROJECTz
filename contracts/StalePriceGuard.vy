# pragma version ==0.4.3
"""
@title StalePriceGuard
@license MIT
@notice A consumer of a Chainlink price feed that answers only with a price it can stand behind:
        from a finished round, positive, not from the future, no older than the age it was given,
        within the bounds it was given, and scaled exactly to eighteen decimals. On an L2 it also
        refuses any price while the sequencer is down, and until it has been back up for a grace
        period, as Chainlink advises.
@dev The feeds are read with raw_call, so a feed that reverts, answers too little or too much
     data, or answers words out of range is refused with a reason, and try_price and check don't
     revert, whatever the feeds answer, given gas enough to finish on the 64th of it that a call
     to a feed leaves them.
"""

# Why an answer is refused, as check() reports it. OK is a price it stands behind.
OK: constant(uint8) = 0
FEED_FAILED: constant(uint8) = 1
DECIMALS_FAILED: constant(uint8) = 2
UNFINISHED: constant(uint8) = 3
NOT_POSITIVE: constant(uint8) = 4
FROM_THE_FUTURE: constant(uint8) = 5
STALE: constant(uint8) = 6
OUT_OF_BOUNDS: constant(uint8) = 7
SEQUENCER_FAILED: constant(uint8) = 8
SEQUENCER_DOWN: constant(uint8) = 9
GRACE_PERIOD: constant(uint8) = 10

# A feed's answer is five words: its round, the answer, when the round started, when it was
# updated, and the round the answer was computed in. Its decimals are one word. A byte more than
# that is read, so an answer that's too long shows as the wrong length, as one that's too short does.
ROUND_BYTES: constant(uint256) = 160
DECIMALS_BYTES: constant(uint256) = 32
MAX_DECIMALS: constant(uint256) = 18
MAX_ROUND: constant(uint256) = 1208925819614629174706175  # 2**80 - 1, the widest uint80
# What an answer of each number of decimals is multiplied by to have eighteen: 10 ** (18 - d).
# A table rather than a power, which is as exact, and which a symbolic checker can reason about.
SCALES: constant(uint256[19]) = [
    1000000000000000000, 100000000000000000, 10000000000000000, 1000000000000000,
    100000000000000, 10000000000000, 1000000000000, 100000000000, 10000000000, 1000000000,
    100000000, 10000000, 1000000, 100000, 10000, 1000, 100, 10, 1,
]


# The five words as they're decoded, which can't fail, before each is checked against its width.
struct Words:
    round_id: uint256
    answer: int256
    started_at: uint256
    updated_at: uint256
    answered_in: uint256


# A feed's latest round, with ok false if the feed reverted or answered malformed data.
struct Round:
    ok: bool
    round_id: uint256
    answer: int256
    started_at: uint256
    updated_at: uint256
    answered_in: uint256


# A price, with eighteen decimals, and OK, or 0 and why it's refused.
struct Verdict:
    price: uint256
    status: uint8


FEED: public(immutable(address))
MAX_AGE: public(immutable(uint256))
SEQUENCER: public(immutable(address))
GRACE: public(immutable(uint256))
MIN_PRICE: public(immutable(uint256))
MAX_PRICE: public(immutable(uint256))


@deploy
def __init__(
    feed_: address,
    max_age_: uint256,
    sequencer_: address,
    grace_: uint256,
    min_price_: uint256,
    max_price_: uint256,
):
    """
    @notice Sets the feed, how old its answer may be in seconds, the L2 sequencer's uptime feed
            and its grace period in seconds, and the bounds a price must be within, with
            eighteen decimals.
    @param feed_ The price feed, or its proxy, which must be a contract.
    @param max_age_ The most seconds since the answer was updated: its heartbeat and a margin.
    @param sequencer_ The L2's sequencer uptime feed, or the empty address on a chain without one.
    @param grace_ The seconds the sequencer must have been back up before a price is trusted.
    @param min_price_ The least price accepted, with eighteen decimals, at least 1.
    @param max_price_ The most price accepted, with eighteen decimals.
    """
    assert feed_.is_contract, "StalePriceGuard: the feed isn't a contract"
    assert max_age_ != 0, "StalePriceGuard: an answer must be allowed some age"
    assert sequencer_ == empty(address) or sequencer_.is_contract, "StalePriceGuard: the sequencer feed isn't a contract"
    assert min_price_ != 0 and min_price_ <= max_price_, "StalePriceGuard: the bounds are empty"
    FEED = feed_
    MAX_AGE = max_age_
    SEQUENCER = sequencer_
    GRACE = grace_
    MIN_PRICE = min_price_
    MAX_PRICE = max_price_


@internal
@view
def _round(feed: address) -> Round:
    """
    @notice A feed's latest round, with ok false if it reverted or answered malformed data.
    """
    ok: bool = False
    data: Bytes[ROUND_BYTES + 1] = b""
    ok, data = raw_call(feed, method_id("latestRoundData()"), max_outsize=ROUND_BYTES + 1, is_static_call=True, revert_on_failure=False)
    if not ok or len(data) != ROUND_BYTES:
        return empty(Round)
    w: Words = abi_decode(data, Words)
    if w.round_id > MAX_ROUND or w.answered_in > MAX_ROUND:
        return empty(Round)
    return Round(ok=True, round_id=w.round_id, answer=w.answer, started_at=w.started_at, updated_at=w.updated_at, answered_in=w.answered_in)


@internal
@view
def _decimals() -> uint256:
    """
    @notice The feed's decimals, or more than 18 if it reverted or answered malformed data.
    """
    ok: bool = False
    data: Bytes[DECIMALS_BYTES + 1] = b""
    ok, data = raw_call(FEED, method_id("decimals()"), max_outsize=DECIMALS_BYTES + 1, is_static_call=True, revert_on_failure=False)
    if not ok or len(data) != DECIMALS_BYTES:
        return max_value(uint256)
    return abi_decode(data, uint256)


@internal
@view
def _sequencer() -> uint8:
    """
    @notice OK if there's no sequencer to check, or it has been up for longer than the grace
            period. Its feed answers 0 while it's up and 1 while it's down, and its round's start
            is when it last changed.
    """
    if SEQUENCER == empty(address):
        return OK
    r: Round = self._round(SEQUENCER)
    # A start of 0 is a feed not yet initialised, and one in the future can't be right.
    if not r.ok or r.started_at == 0 or r.started_at > block.timestamp or (r.answer != 0 and r.answer != 1):
        return SEQUENCER_FAILED
    if r.answer == 1:
        return SEQUENCER_DOWN
    if block.timestamp - r.started_at <= GRACE:
        return GRACE_PERIOD
    return OK


@internal
@view
def _check() -> Verdict:
    """
    @notice The price with eighteen decimals and OK, or 0 and why it's refused.
    """
    status: uint8 = self._sequencer()
    if status != OK:
        return Verdict(price=0, status=status)
    decimals: uint256 = self._decimals()
    if decimals > MAX_DECIMALS:
        return Verdict(price=0, status=DECIMALS_FAILED)
    r: Round = self._round(FEED)
    if not r.ok:
        return Verdict(price=0, status=FEED_FAILED)
    # A round with no update time hasn't finished, and an answer from an earlier round is old.
    if r.updated_at == 0 or r.answered_in < r.round_id:
        return Verdict(price=0, status=UNFINISHED)
    if r.answer <= 0:
        return Verdict(price=0, status=NOT_POSITIVE)
    if r.updated_at > block.timestamp:
        return Verdict(price=0, status=FROM_THE_FUTURE)
    if block.timestamp - r.updated_at > MAX_AGE:
        return Verdict(price=0, status=STALE)
    scale: uint256 = SCALES[decimals]
    answer: uint256 = convert(r.answer, uint256)
    # Compared before it's scaled, so a huge answer is out of bounds rather than an overflow.
    if answer > MAX_PRICE // scale:
        return Verdict(price=0, status=OUT_OF_BOUNDS)
    # Past that check, answer * scale is at most MAX_PRICE, so it can't overflow, and the
    # multiplication needs no check of its own.
    price: uint256 = unsafe_mul(answer, scale)
    if price < MIN_PRICE:
        return Verdict(price=0, status=OUT_OF_BOUNDS)
    return Verdict(price=price, status=OK)


@external
@view
def price() -> uint256:
    """
    @notice The latest price, with eighteen decimals, or a revert saying why not.
    """
    v: Verdict = self._check()
    assert v.status != FEED_FAILED, "StalePriceGuard: the feed failed"
    assert v.status != DECIMALS_FAILED, "StalePriceGuard: the feed's decimals failed, or are over 18"
    assert v.status != UNFINISHED, "StalePriceGuard: the round isn't finished"
    assert v.status != NOT_POSITIVE, "StalePriceGuard: the answer isn't positive"
    assert v.status != FROM_THE_FUTURE, "StalePriceGuard: the answer is from the future"
    assert v.status != STALE, "StalePriceGuard: the answer is stale"
    assert v.status != OUT_OF_BOUNDS, "StalePriceGuard: the price is out of bounds"
    assert v.status != SEQUENCER_FAILED, "StalePriceGuard: the sequencer feed failed"
    assert v.status != SEQUENCER_DOWN, "StalePriceGuard: the sequencer is down"
    assert v.status != GRACE_PERIOD, "StalePriceGuard: the sequencer is in its grace period"
    return v.price


@external
@view
def try_price() -> (bool, uint256):
    """
    @notice The latest price and true, or false and 0 instead of a revert.
    """
    v: Verdict = self._check()
    return v.status == OK, v.price


@external
@view
def check() -> (uint256, uint8):
    """
    @notice The latest price and 0, or 0 and the reason it's refused: 1 the feed failed, 2 its
            decimals failed or are over 18, 3 the round isn't finished, 4 the answer isn't
            positive, 5 it's from the future, 6 it's stale, 7 it's out of bounds, 8 the sequencer
            feed failed, 9 the sequencer is down, 10 it's in its grace period.
    """
    v: Verdict = self._check()
    return v.price, v.status


@external
@view
def sequencer_is_up() -> bool:
    """
    @notice Whether the L2's sequencer has been up for longer than the grace period, or there's
            no sequencer to check.
    """
    return self._sequencer() == OK
