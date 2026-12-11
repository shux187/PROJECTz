"""Fixtures for the payroll's tests, on titanoboa's local EVM: a test token of 6 decimals, like
USDC, the payroll, an employer with funds and a worker, a model of what a stream earns, and
hostile tokens that misbehave in the ways real ones do."""

import functools
import os

import boa
import pytest
from hypothesis import settings

SCALE = 10**18
DAY = 86400
MONTH = 30 * DAY
UNITS = 10**6  # one token of 6 decimals
MAX_FUNDED = 2**128 - 1
MAX_TIME = 2**64 - 1

# The payroll's source. scripts/mutants.py points the tests at copies of it with bugs planted, and
# keeps Hypothesis from saving the examples that find them.
PAYROLL = os.environ.get("PAYROLL_SOURCE", "contracts/StreamingPayroll.vy")
if "PAYROLL_SOURCE" in os.environ:
    settings.register_profile("mutants", database=None)
    settings.load_profile("mutants")


def now() -> int:
    """The local EVM's block time."""
    return boa.env.evm.patch.timestamp


def model_earned(rate: int, start: int, cliff: int, funded: int, t: int) -> int:
    """What a stream has earned by time t, worked out in Python's whole numbers: nothing before
    the cliff, then rate times the seconds since the start, over SCALE, rounded down, up to its
    funds."""
    if t < cliff:
        return 0
    return min(funded, rate * (t - start) // SCALE)


@functools.cache
def deployer(path: str):
    """A contract compiled once, to deploy as often as the tests need."""
    return boa.load_partial(path)


@functools.cache
def deployer_of(source: str, name: str):
    """A contract compiled once from source."""
    return boa.loads_partial(source, name=name)


def deploy_token(decimals: int = 6):
    return deployer("contracts/MockToken.vy").deploy("Test USD", "tUSD", decimals)


def deploy_payroll(token):
    return deployer(PAYROLL).deploy(token.address)


def fund(token, payroll, who, amount: int = 10**9 * UNITS) -> None:
    """Mints a test balance to who, and approves the payroll to take all of it."""
    token.mint(who, amount)
    with boa.env.prank(who):
        token.approve(payroll.address, 2**256 - 1)


def open_stream(payroll, employer, worker, rate, start=0, cliff=0, amount=10_000 * UNITS) -> int:
    with boa.env.prank(employer):
        return payroll.open(worker, rate, start, cliff, amount)


@pytest.fixture
def token():
    return deploy_token()


@pytest.fixture
def payroll(token):
    return deploy_payroll(token)


@pytest.fixture
def employer(token, payroll):
    who = boa.env.generate_address("employer")
    fund(token, payroll, who)
    return who


@pytest.fixture
def worker():
    return boa.env.generate_address("worker")


@pytest.fixture
def salary(payroll):
    """The rate of a salary of 3,000 a month."""
    return payroll.rate_for(3_000 * UNITS, MONTH)


# Hostile tokens. Each is a plain token like MockToken but for one thing.

# Takes a fee of 1% from every transfer once it's told to, so less arrives than was sent.
FEE_TOKEN = """
balanceOf: public(HashMap[address, uint256])
allowance: public(HashMap[address, HashMap[address, uint256]])
charging: public(bool)

@external
def charge(charging: bool):
    self.charging = charging

@external
def mint(to: address, amount: uint256):
    self.balanceOf[to] += amount

@external
def approve(spender: address, amount: uint256) -> bool:
    self.allowance[msg.sender][spender] = amount
    return True

@internal
def _move(sender: address, to: address, amount: uint256):
    self.balanceOf[sender] -= amount
    fee: uint256 = amount // 100 if self.charging else 0
    self.balanceOf[to] += amount - fee

@external
def transfer(to: address, amount: uint256) -> bool:
    self._move(msg.sender, to, amount)
    return True

@external
def transferFrom(sender: address, to: address, amount: uint256) -> bool:
    self.allowance[sender][msg.sender] -= amount
    self._move(sender, to, amount)
    return True
"""

# Returns false instead of reverting, and moves nothing, once it's told to.
FALSE_TOKEN = """
balanceOf: public(HashMap[address, uint256])
allowance: public(HashMap[address, HashMap[address, uint256]])
failing: public(bool)

@external
def fail(failing: bool):
    self.failing = failing

@external
def mint(to: address, amount: uint256):
    self.balanceOf[to] += amount

@external
def approve(spender: address, amount: uint256) -> bool:
    self.allowance[msg.sender][spender] = amount
    return True

@external
def transfer(to: address, amount: uint256) -> bool:
    if self.failing:
        return False
    self.balanceOf[msg.sender] -= amount
    self.balanceOf[to] += amount
    return True

@external
def transferFrom(sender: address, to: address, amount: uint256) -> bool:
    if self.failing:
        return False
    self.allowance[sender][msg.sender] -= amount
    self.balanceOf[sender] -= amount
    self.balanceOf[to] += amount
    return True
"""

# Returns nothing from transfer and transferFrom, as USDT does on Ethereum.
SILENT_TOKEN = """
balanceOf: public(HashMap[address, uint256])
allowance: public(HashMap[address, HashMap[address, uint256]])

@external
def mint(to: address, amount: uint256):
    self.balanceOf[to] += amount

@external
def approve(spender: address, amount: uint256) -> bool:
    self.allowance[msg.sender][spender] = amount
    return True

@external
def transfer(to: address, amount: uint256):
    self.balanceOf[msg.sender] -= amount
    self.balanceOf[to] += amount

@external
def transferFrom(sender: address, to: address, amount: uint256):
    self.allowance[sender][msg.sender] -= amount
    self.balanceOf[sender] -= amount
    self.balanceOf[to] += amount
"""

# Refuses transfers to an address on its block list, as USDC does.
BLOCKING_TOKEN = """
balanceOf: public(HashMap[address, uint256])
allowance: public(HashMap[address, HashMap[address, uint256]])
blocked: public(HashMap[address, bool])

@external
def block(who: address, blocked: bool):
    self.blocked[who] = blocked

@external
def mint(to: address, amount: uint256):
    self.balanceOf[to] += amount

@external
def approve(spender: address, amount: uint256) -> bool:
    self.allowance[msg.sender][spender] = amount
    return True

@internal
def _move(sender: address, to: address, amount: uint256):
    assert not self.blocked[to], "blocked"
    self.balanceOf[sender] -= amount
    self.balanceOf[to] += amount

@external
def transfer(to: address, amount: uint256) -> bool:
    self._move(msg.sender, to, amount)
    return True

@external
def transferFrom(sender: address, to: address, amount: uint256) -> bool:
    self.allowance[sender][msg.sender] -= amount
    self._move(sender, to, amount)
    return True
"""

# Calls back into the payroll from inside a transfer, as the worker of a stream, and records
# whether the call got in: a hook like an ERC-777 token's would let a contract do the same.
REENTRANT_TOKEN = """
balanceOf: public(HashMap[address, uint256])
allowance: public(HashMap[address, HashMap[address, uint256]])
target: public(address)
stream_id: public(uint256)
attacking: public(bool)
tried: public(bool)
got_in: public(bool)

@external
def attack(target: address, stream_id: uint256):
    self.target = target
    self.stream_id = stream_id
    self.attacking = True

@external
def withdraw_from(target: address, stream_id: uint256) -> uint256:
    return abi_decode(raw_call(target, abi_encode(stream_id, method_id=method_id("withdraw(uint256)")), max_outsize=32), uint256)

@external
def mint(to: address, amount: uint256):
    self.balanceOf[to] += amount

@external
def approve(spender: address, amount: uint256) -> bool:
    self.allowance[msg.sender][spender] = amount
    return True

@external
def transfer(to: address, amount: uint256) -> bool:
    self.balanceOf[msg.sender] -= amount
    self.balanceOf[to] += amount
    if self.attacking:
        self.attacking = False
        self.tried = True
        self.got_in = raw_call(self.target, abi_encode(self.stream_id, method_id=method_id("withdraw(uint256)")), revert_on_failure=False)
    return True

@external
def transferFrom(sender: address, to: address, amount: uint256) -> bool:
    self.allowance[sender][msg.sender] -= amount
    self.balanceOf[sender] -= amount
    self.balanceOf[to] += amount
    return True
"""


def hostile(source: str, name: str):
    return deployer_of(source, name).deploy()
