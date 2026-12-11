# pragma version ==0.4.3
"""
@title StreamingPayroll
@license MIT
@notice Pays a token by the second, from employers to their workers. An employer opens a stream
        for a worker, with a rate, a start and an optional cliff, and funds it. The worker can
        withdraw what they've earned at any time, to the second. The employer can top streams up,
        one at a time or a whole payroll at once, and can cancel one at any time: the worker keeps
        what they've earned, and the employer gets the rest back at once.
@dev A rate is token units a second, times 10**18, so a salary is paid exactly to the unit,
     whatever the token's decimals. What a stream has earned is worked out from its start each
     time, rather than added up as it goes, so rounding never builds up. A stream that runs dry
     keeps accruing, and the next top up pays the worker what they're owed first.
"""

from ethereum.ercs import IERC20

# Rates are token units a second, times this.
SCALE: constant(uint256) = 1000000000000000000  # 10**18
# The most a stream can hold, 2**128 - 1, so that its funds times SCALE fit easily in 256 bits.
MAX_FUNDED: constant(uint256) = 340282366920938463463374607431768211455
# The latest a stream can start, and the longest its cliff can be, 2**64 - 1 seconds, so that
# adding a duration to a time can't overflow.
MAX_TIME: constant(uint256) = 18446744073709551615
# The most streams one batch can top up.
MAX_BATCH: constant(uint256) = 100


struct Stream:
    employer: address
    worker: address
    # Token units a second, times SCALE.
    rate: uint256
    # When pay starts to accrue.
    start: uint256
    # The time before which nothing is earned, at or after the start.
    cliff: uint256
    # All that's been paid in, less what cancelling returned to the employer.
    funded: uint256
    # All the worker has withdrawn.
    withdrawn: uint256
    # When it was cancelled, if it was.
    ended: uint256
    cancelled: bool


event Opened:
    stream_id: indexed(uint256)
    employer: indexed(address)
    worker: indexed(address)
    rate: uint256
    start: uint256
    cliff: uint256
    amount: uint256


event ToppedUp:
    stream_id: indexed(uint256)
    amount: uint256
    funded: uint256


event Withdrawn:
    stream_id: indexed(uint256)
    worker: indexed(address)
    amount: uint256


event Cancelled:
    stream_id: indexed(uint256)
    earned: uint256
    returned: uint256


TOKEN: public(immutable(IERC20))
# Every stream, by its number: the first is 1.
streams: public(HashMap[uint256, Stream])
# How many streams have been opened.
count: public(uint256)


@deploy
def __init__(token: address):
    """
    @notice Sets the token everyone is paid in.
    @param token An ERC-20 token that moves exactly the amount asked: not one that takes a fee on
           transfers, which is refused, or one whose balances change by themselves.
    """
    assert token.is_contract, "StreamingPayroll: the token isn't a contract"
    TOKEN = IERC20(token)


@internal
@pure
def _lasts(funded: uint256, rate: uint256) -> uint256:
    """
    @notice How many seconds a stream's funds last: the fewest after which rate * seconds,
            divided by SCALE, reaches funded.
    """
    if funded == 0:
        return 0
    # At most MAX_FUNDED * SCALE, under 2**188, so it can't overflow.
    total: uint256 = funded * SCALE
    return total // rate + (1 if total % rate != 0 else 0)


@internal
@view
def _earned(s: Stream, t: uint256) -> uint256:
    """
    @notice All a stream has earned by time t, withdrawn or not: nothing before its cliff, then
            rate * seconds since the start, divided by SCALE and rounded down, up to its funds.
    @dev Below _lasts(), rate * elapsed is under funded * SCALE, so it can't overflow, and the
         result is under funded. A cancelled stream's funds are what it had earned, which it has
         reached, so what it has earned stays the same from then on.
    """
    if t < s.cliff:
        return 0
    elapsed: uint256 = t - s.start
    if elapsed >= self._lasts(s.funded, s.rate):
        return s.funded
    return s.rate * elapsed // SCALE


@internal
def _pull(sender: address, amount: uint256):
    """
    @notice Takes amount of the token from sender, refusing a token that delivers less.
    """
    before: uint256 = staticcall TOKEN.balanceOf(self)
    ok: bool = extcall TOKEN.transferFrom(sender, self, amount, default_return_value=True)
    assert ok, "StreamingPayroll: the token transfer failed"
    assert staticcall TOKEN.balanceOf(self) == before + amount, "StreamingPayroll: the token didn't arrive in full"


@internal
def _push(to: address, amount: uint256):
    """
    @notice Sends amount of the token to an address.
    """
    ok: bool = extcall TOKEN.transfer(to, amount, default_return_value=True)
    assert ok, "StreamingPayroll: the token transfer failed"


@internal
def _add(stream_id: uint256, amount: uint256):
    """
    @notice Adds funds to one of the sender's streams, which isn't cancelled.
    """
    assert self.streams[stream_id].employer == msg.sender, "StreamingPayroll: only the employer can top up"
    assert not self.streams[stream_id].cancelled, "StreamingPayroll: the stream is cancelled"
    assert amount != 0, "StreamingPayroll: nothing to add"
    funded: uint256 = self.streams[stream_id].funded + amount
    assert funded <= MAX_FUNDED, "StreamingPayroll: that's more than a stream can hold"
    self.streams[stream_id].funded = funded
    log ToppedUp(stream_id=stream_id, amount=amount, funded=funded)


@external
@nonreentrant
def open(worker: address, rate: uint256, start: uint256, cliff: uint256, amount: uint256) -> uint256:
    """
    @notice Opens a stream from the sender to a worker, and funds it.
    @param worker Who is paid.
    @param rate Token units a second, times 10**18. rate_for() works one out.
    @param start When pay starts to accrue, or 0 for now. It can't be in the past.
    @param cliff Seconds after the start before anything is earned, or 0 for none. At the cliff,
           all that has accrued since the start is earned at once.
    @param amount The funds to start with, which the sender must have approved.
    @return The stream's number.
    """
    assert worker != empty(address) and worker != self, "StreamingPayroll: no worker to pay"
    assert rate != 0, "StreamingPayroll: the rate is zero"
    assert amount != 0, "StreamingPayroll: a stream needs funds"
    assert amount <= MAX_FUNDED, "StreamingPayroll: that's more than a stream can hold"
    begins: uint256 = start
    if begins == 0:
        begins = block.timestamp
    assert begins >= block.timestamp, "StreamingPayroll: the start is in the past"
    assert begins <= MAX_TIME and cliff <= MAX_TIME, "StreamingPayroll: the start or cliff is too far off"
    stream_id: uint256 = self.count + 1
    self.count = stream_id
    self.streams[stream_id] = Stream(
        employer=msg.sender,
        worker=worker,
        rate=rate,
        start=begins,
        cliff=begins + cliff,
        funded=amount,
        withdrawn=0,
        ended=0,
        cancelled=False,
    )
    log Opened(stream_id=stream_id, employer=msg.sender, worker=worker, rate=rate, start=begins, cliff=begins + cliff, amount=amount)
    self._pull(msg.sender, amount)
    return stream_id


@external
@nonreentrant
def top_up(stream_id: uint256, amount: uint256):
    """
    @notice Adds funds to one of the sender's streams, which makes it last longer.
    """
    self._add(stream_id, amount)
    self._pull(msg.sender, amount)


@external
@nonreentrant
def top_up_many(stream_ids: DynArray[uint256, MAX_BATCH], amounts: DynArray[uint256, MAX_BATCH]):
    """
    @notice Adds funds to many of the sender's streams at once, such as a whole payroll, with one
            transfer of the total. A stream can appear more than once.
    """
    assert len(stream_ids) != 0 and len(stream_ids) == len(amounts), "StreamingPayroll: a stream for each amount"
    total: uint256 = 0
    for i: uint256 in range(len(stream_ids), bound=MAX_BATCH):
        self._add(stream_ids[i], amounts[i])
        # Each is at most MAX_FUNDED, so a hundred can't overflow.
        total += amounts[i]
    self._pull(msg.sender, total)


@external
@nonreentrant
def withdraw(stream_id: uint256) -> uint256:
    """
    @notice Pays the worker all they've earned and not yet withdrawn.
    @return What was paid, which may be 0.
    """
    s: Stream = self.streams[stream_id]
    assert s.worker == msg.sender, "StreamingPayroll: only the worker can withdraw"
    amount: uint256 = self._earned(s, block.timestamp) - s.withdrawn
    if amount == 0:
        return 0
    self.streams[stream_id].withdrawn = s.withdrawn + amount
    log Withdrawn(stream_id=stream_id, worker=msg.sender, amount=amount)
    self._push(msg.sender, amount)
    return amount


@external
@nonreentrant
def cancel(stream_id: uint256):
    """
    @notice Ends one of the sender's streams now. What the worker has earned stays theirs, to
            withdraw whenever they like, and the rest goes back to the employer at once.
    @dev The worker isn't paid here, so a worker the token won't pay can't stop the employer
         ending the stream.
    """
    s: Stream = self.streams[stream_id]
    assert s.employer == msg.sender, "StreamingPayroll: only the employer can cancel"
    assert not s.cancelled, "StreamingPayroll: the stream is already cancelled"
    earned: uint256 = self._earned(s, block.timestamp)
    returned: uint256 = s.funded - earned
    self.streams[stream_id].funded = earned
    self.streams[stream_id].ended = block.timestamp
    self.streams[stream_id].cancelled = True
    log Cancelled(stream_id=stream_id, earned=earned, returned=returned)
    if returned != 0:
        self._push(msg.sender, returned)


@external
@view
def earned(stream_id: uint256) -> uint256:
    """
    @notice All the worker has earned so far, withdrawn or not.
    """
    return self._earned(self.streams[stream_id], block.timestamp)


@external
@view
def withdrawable(stream_id: uint256) -> uint256:
    """
    @notice What the worker has earned and not yet withdrawn.
    """
    s: Stream = self.streams[stream_id]
    return self._earned(s, block.timestamp) - s.withdrawn


@external
@view
def runs_out(stream_id: uint256) -> uint256:
    """
    @notice When a stream stops paying: when its funds will be used up, or when it was cancelled.
            0 for a stream that doesn't exist.
    """
    s: Stream = self.streams[stream_id]
    if s.employer == empty(address):
        return 0
    if s.cancelled:
        return s.ended
    return s.start + self._lasts(s.funded, s.rate)


@external
@pure
def rate_for(amount: uint256, seconds: uint256) -> uint256:
    """
    @notice The rate that pays amount over so many seconds, rounded down, so it never pays more.
    """
    assert seconds != 0, "StreamingPayroll: no time to pay it in"
    return amount * SCALE // seconds
