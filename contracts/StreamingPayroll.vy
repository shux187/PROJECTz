# pragma version ~=0.4.3
"""
@title StreamingPayroll
@license MIT
@notice Streams of a token from an employer to its workers.
@dev A skeleton: every function reverts until it's built.
"""


struct Stream:
    employer: address
    worker: address
    rate: uint256
    start: uint256
    cliff: uint256
    funded: uint256
    withdrawn: uint256
    ended: uint256


@deploy
def __init__(token: address):
    """
    @notice Sets the token everyone is paid in.
    """
    raise "not built yet"


@external
def open(worker: address, rate: uint256, cliff: uint256, amount: uint256) -> uint256:
    """
    @notice Opens and funds a stream.
    """
    raise "not built yet"


@external
def top_up(stream_id: uint256, amount: uint256):
    """
    @notice Adds to a stream.
    """
    raise "not built yet"


@external
def withdraw(stream_id: uint256) -> uint256:
    """
    @notice Pays the worker what's been earned.
    """
    raise "not built yet"


@external
def cancel(stream_id: uint256):
    """
    @notice Ends a stream, paying what's earned and returning the rest.
    """
    raise "not built yet"


@external
@view
def earned(stream_id: uint256) -> uint256:
    """
    @notice What the worker has earned and not withdrawn.
    """
    raise "not built yet"


@external
@view
def runs_out(stream_id: uint256) -> uint256:
    """
    @notice When a stream's funds will be used up.
    """
    raise "not built yet"
