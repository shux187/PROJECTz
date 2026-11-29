"""The README's example: the guard on titanoboa's local EVM, against a mock feed set to each way an
answer can be wrong, and an L2 sequencer that goes down and comes back. With --fork, it then reads
Chainlink's ETH/USD feed on a fork of Sepolia, through a public RPC, which only reads.

    uv run python scripts/demo.py
    uv run python scripts/demo.py --fork https://ethereum-sepolia-rpc.publicnode.com

It fails unless every answer is what it should be.
"""

import argparse
import sys
import time

import boa

HOUR = 3600
EMPTY = "0x0000000000000000000000000000000000000000"
# Chainlink's ETH/USD price feed on Sepolia, from its list of feeds' addresses.
SEPOLIA_ETH_USD = "0x694AA1769357215DE4FAC081bf1f309aDC325306"
STATUS = [
    "OK",
    "the feed failed",
    "its decimals failed, or are over 18",
    "the round isn't finished",
    "the answer isn't positive",
    "it's from the future",
    "it's stale",
    "it's out of bounds",
    "the sequencer feed failed",
    "the sequencer is down",
    "the sequencer is in its grace period",
]


def show(what: str, guard, expect: int) -> None:
    price, status = guard.check()
    shown = f"{price / 10**18:,.8f}" if status == 0 else "refused"
    print(f"{what:<52} {shown:>18}   {status:>2}: {STATUS[status]}")
    if status != expect:
        sys.exit(f"That should have been {expect}: {STATUS[expect]}.")


def local() -> None:
    now = boa.env.evm.patch.timestamp
    feed = boa.load("contracts/MockFeed.vy", 8)
    sequencer = boa.load("contracts/MockFeed.vy", 0)
    sequencer.set_answer(0, now - 2 * HOUR)
    guard = boa.load(
        "contracts/StalePriceGuard.vy",
        feed.address,
        HOUR,
        sequencer.address,
        HOUR,
        100 * 10**18,
        100_000 * 10**18,
    )
    print("A feed of 8 decimals, a maximum age and a grace period of an hour, bounds of")
    print("100 to 100,000, on an L2 whose sequencer has been up for two hours:")
    print()
    feed.set_answer(2000_12345678, now)
    show("an answer of 2000.12345678, just now", guard, 0)
    feed.set_answer(2000_12345678, now - HOUR)
    show("the same, an hour old", guard, 0)
    feed.set_answer(2000_12345678, now - HOUR - 1)
    show("the same, an hour and a second old", guard, 6)
    feed.set_answer(2000_12345678, now + 60)
    show("the same, a minute in the future", guard, 5)
    feed.set_answer(0, now)
    show("an answer of 0", guard, 4)
    feed.set_answer(-1, now)
    show("an answer of -0.00000001", guard, 4)
    feed.set_answer(99_99999999, now)
    show("an answer of 99.99999999, under the bounds", guard, 7)
    feed.set_answer(2000_12345678, 0)
    show("a round not yet updated", guard, 3)
    feed.set_answer(2000_12345678, now)
    feed.set_round(9, 8, now)
    show("an answer carried over from an earlier round", guard, 3)
    feed.set_answer(2000_12345678, now)
    feed.set_mode(1)
    show("a feed that reverts", guard, 1)
    feed.set_mode(2)
    show("a feed whose decimals() reverts", guard, 2)
    feed.set_mode(0)
    feed.set_decimals(6)
    show("its decimals changed to 6: 200012.345678", guard, 7)
    feed.set_answer(2000_123456, now)
    show("an answer of 2000.123456, with 6 decimals", guard, 0)
    feed.set_decimals(8)
    feed.set_answer(2000_12345678, now)
    sequencer.set_answer(1, now)
    show("the sequencer goes down", guard, 9)
    sequencer.set_answer(0, now)
    show("the sequencer comes back up", guard, 10)
    boa.env.time_travel(seconds=HOUR)
    feed.set_answer(2000_12345678, boa.env.evm.patch.timestamp)
    show("an hour later, the last second of its grace", guard, 10)
    boa.env.time_travel(seconds=1)
    feed.set_answer(2000_12345678, boa.env.evm.patch.timestamp)
    show("a second after that", guard, 0)
    print()
    print("try_price():", guard.try_price(), "  price():", guard.price())


def fork(url: str) -> None:
    # The local EVM's mocks are done with, so its state can go.
    boa.fork(url, allow_dirty=True)
    feed = boa.loads_abi(
        """[
          {"name": "decimals", "type": "function", "stateMutability": "view", "inputs": [],
           "outputs": [{"name": "", "type": "uint8"}]},
          {"name": "description", "type": "function", "stateMutability": "view", "inputs": [],
           "outputs": [{"name": "", "type": "string"}]},
          {"name": "latestRoundData", "type": "function", "stateMutability": "view",
           "inputs": [], "outputs": [{"name": "roundId", "type": "uint80"},
           {"name": "answer", "type": "int256"}, {"name": "startedAt", "type": "uint256"},
           {"name": "updatedAt", "type": "uint256"},
           {"name": "answeredInRound", "type": "uint80"}]}
        ]""",
        name="AggregatorV3",
    ).at(SEPOLIA_ETH_USD)
    round_id, answer, _, updated_at, _ = feed.latestRoundData()
    block = boa.env.evm.patch.block_number
    age = boa.env.evm.patch.timestamp - updated_at
    print()
    print(f"Chainlink's {feed.description()} feed on a fork of Sepolia, at block {block}:")
    print(f"round {round_id}, an answer of {answer} with {feed.decimals()} decimals,")
    print(f"updated {age} seconds before the block")
    print()
    # Sepolia is an L1, so there's no sequencer to check. The age allowed is a day, which is
    # generous, and the bounds are 1 to 1,000,000 dollars.
    guard = boa.load(
        "contracts/StalePriceGuard.vy", SEPOLIA_ETH_USD, 86400, EMPTY, 0, 10**18, 10**24
    )
    show("ETH/USD through the guard, allowing a day's age", guard, 0 if age <= 86400 else 6)
    if age >= 2:
        strict = boa.load(
            "contracts/StalePriceGuard.vy", SEPOLIA_ETH_USD, age - 1, EMPTY, 0, 10**18, 10**24
        )
        show("the same, allowing a second less than its age", strict, 6)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--fork", metavar="RPC_URL", help="also read Sepolia's ETH/USD feed")
    args = parser.parse_args()
    started = time.time()
    local()
    if args.fork:
        fork(args.fork)
    print()
    print(f"Every answer was what it should be ({time.time() - started:.1f} s).")


if __name__ == "__main__":
    main()
