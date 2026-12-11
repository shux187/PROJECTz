"""The README's example: a payroll of three on titanoboa's local EVM, paid in a test token of 6
decimals, like USDC, over a month. With --fork, it then streams Circle's test USDC on a fork of
Base Sepolia, through a public RPC, which it only reads from: the fork is local, and nothing is
sent to the network.

    uv run python scripts/demo.py
    uv run python scripts/demo.py --fork https://sepolia.base.org

It fails unless every figure is what it should be.
"""

import argparse
import sys

import boa

DAY = 86400
MONTH = 30 * DAY
SCALE = 10**18
UNITS = 10**6
# Circle's test USDC on Base Sepolia, from Circle's list of USDC addresses.
BASE_SEPOLIA_USDC = "0x036CbD53842c5426634e7929541eC2318f3dCF7e"
BASE_SEPOLIA_CHAIN_ID = 84532


def usd(units: int) -> str:
    return f"{units / UNITS:,.6f}"


def check(what: str, got: int, want: int) -> None:
    if got != want:
        sys.exit(f"{what}: got {got}, but it should be {want}.")


def local() -> None:
    token = boa.load("contracts/MockToken.vy", "Test USD", "tUSD", 6)
    payroll = boa.load("contracts/StreamingPayroll.vy", token.address)
    employer = boa.env.generate_address("employer")
    ada, grace, alan = (boa.env.generate_address(n) for n in ("ada", "grace", "alan"))
    token.mint(employer, 20_000 * UNITS)
    with boa.env.prank(employer):
        token.approve(payroll.address, 2**256 - 1)
    t0 = boa.env.evm.patch.timestamp

    print("A payroll of three, paid in a test token of 6 decimals, on titanoboa's local EVM:")
    print()
    plan = [
        ("Ada", ada, 3_000, 0, 0, "3,000 a month, from now"),
        ("Grace", grace, 4_500, 0, 14 * DAY, "4,500 a month, with a cliff of 14 days"),
        ("Alan", alan, 2_400, t0 + 7 * DAY, 0, "2,400 a month, from day 7"),
    ]
    ids = {}
    rates = {}
    with boa.env.prank(employer):
        for name, who, salary, start, cliff, what in plan:
            rates[name] = payroll.rate_for(salary * UNITS, MONTH)
            ids[name] = payroll.open(who, rates[name], start, cliff, 1_000 * UNITS)
            print(f"  {name:<6} {what}, opened with 1,000.000000")
    print()

    def earned(name: str, start: int, cliff: int, funded: int) -> int:
        t = boa.env.evm.patch.timestamp
        return 0 if t < cliff else min(funded, rates[name] * (t - start) // SCALE)

    boa.env.time_travel(seconds=10 * DAY)
    with boa.env.prank(ada):
        paid = payroll.withdraw(ids["Ada"])
    check("Ada's pay for 10 days", paid, earned("Ada", t0, t0, 1_000 * UNITS))
    print(f"Day 10  Ada withdraws {usd(paid)}, for exactly 864,000 seconds.")
    with boa.env.prank(grace):
        paid = payroll.withdraw(ids["Grace"])
    check("Grace's pay before her cliff", paid, 0)
    print("        Grace withdraws 0.000000: her cliff is at day 14.")

    boa.env.time_travel(seconds=5 * DAY)
    with boa.env.prank(employer):
        payroll.top_up_many(list(ids.values()), [2_000 * UNITS] * 3)
    print("Day 15  The employer tops up all three by 2,000.000000, with one transfer of 6,000.")
    ends = {name: payroll.runs_out(sid) for name, sid in ids.items()}
    for name in ids:
        print(f"        {name}'s stream now lasts until day {(ends[name] - t0) / DAY:.2f}.")

    boa.env.time_travel(seconds=5 * DAY)
    alan_earned = earned("Alan", t0 + 7 * DAY, t0 + 7 * DAY, 3_000 * UNITS)
    before = token.balanceOf(employer)
    with boa.env.prank(employer):
        payroll.cancel(ids["Alan"])
    returned = token.balanceOf(employer) - before
    check("what cancelling Alan's stream returns", returned, 3_000 * UNITS - alan_earned)
    print(
        f"Day 20  The employer cancels Alan's stream. He keeps the {usd(alan_earned)} "
        f"he earned in 13 days, and {usd(returned)} goes back."
    )

    boa.env.time_travel(seconds=10 * DAY)
    print("Day 30  Everyone withdraws what they're owed:")
    want = {
        "Ada": earned("Ada", t0, t0, 3_000 * UNITS),
        "Grace": earned("Grace", t0, t0 + 14 * DAY, 3_000 * UNITS),
        "Alan": alan_earned,
    }
    for name, who, *_ in plan:
        with boa.env.prank(who):
            payroll.withdraw(ids[name])
        check(f"{name}'s pay", token.balanceOf(who), want[name])
        print(f"        {name:<6} has been paid {usd(token.balanceOf(who))} in all.")
    owed = sum(payroll.streams(s).funded - payroll.streams(s).withdrawn for s in ids.values())
    held = token.balanceOf(payroll.address)
    check("what the payroll holds", held, owed)
    print(f"        The payroll holds {usd(held)}, exactly what its streams have left.")


def fork(url: str) -> None:
    boa.fork(url, allow_dirty=True)
    chain = boa.env.evm.patch.chain_id
    check("the fork's chain ID", chain, BASE_SEPOLIA_CHAIN_ID)
    usdc = boa.loads_abi(USDC_ABI, name="FiatToken").at(BASE_SEPOLIA_USDC)
    check("USDC's decimals", usdc.decimals(), 6)
    print()
    print(f"On a fork of Base Sepolia (chain {chain}) at block {boa.env.evm.patch.block_number:,}:")
    print(f"{usdc.name()} ({usdc.symbol()}) at {BASE_SEPOLIA_USDC}, the real contract.")
    payroll = boa.load("contracts/StreamingPayroll.vy", BASE_SEPOLIA_USDC)
    employer, worker = boa.env.generate_address("employer"), boa.env.generate_address("worker")
    # On the fork only, USDC's master minter lets the employer mint itself 10,000 test USDC.
    with boa.env.prank(usdc.masterMinter()):
        usdc.configureMinter(employer, 10_000 * UNITS)
    with boa.env.prank(employer):
        usdc.mint(employer, 10_000 * UNITS)
        usdc.approve(payroll.address, 10_000 * UNITS)
        rate = payroll.rate_for(3_000 * UNITS, MONTH)
        sid = payroll.open(worker, rate, 0, 0, 10_000 * UNITS)
    t0 = boa.env.evm.patch.timestamp
    print("The employer opens a stream of 3,000 a month with 10,000.000000 USDC.")
    boa.env.time_travel(seconds=DAY + 1)
    with boa.env.prank(worker):
        paid = payroll.withdraw(sid)
    check("the worker's pay", paid, rate * (boa.env.evm.patch.timestamp - t0) // SCALE)
    check("the worker's USDC", usdc.balanceOf(worker), paid)
    print(f"A day and a second later, the worker withdraws {usd(paid)} USDC.")
    with boa.env.prank(employer):
        payroll.cancel(sid)
    check("USDC left in the payroll", usdc.balanceOf(payroll.address), 0)
    print(f"The employer cancels, and gets {usd(usdc.balanceOf(employer))} USDC back.")


USDC_ABI = """[
 {"type":"function","name":"name","stateMutability":"view","inputs":[],
  "outputs":[{"type":"string"}]},
 {"type":"function","name":"symbol","stateMutability":"view","inputs":[],
  "outputs":[{"type":"string"}]},
 {"type":"function","name":"decimals","stateMutability":"view","inputs":[],
  "outputs":[{"type":"uint8"}]},
 {"type":"function","name":"balanceOf","stateMutability":"view",
  "inputs":[{"name":"account","type":"address"}],"outputs":[{"type":"uint256"}]},
 {"type":"function","name":"masterMinter","stateMutability":"view","inputs":[],
  "outputs":[{"type":"address"}]},
 {"type":"function","name":"configureMinter","stateMutability":"nonpayable",
  "inputs":[{"name":"minter","type":"address"},{"name":"minterAllowedAmount","type":"uint256"}],
  "outputs":[{"type":"bool"}]},
 {"type":"function","name":"mint","stateMutability":"nonpayable",
  "inputs":[{"name":"_to","type":"address"},{"name":"_amount","type":"uint256"}],
  "outputs":[{"type":"bool"}]},
 {"type":"function","name":"approve","stateMutability":"nonpayable",
  "inputs":[{"name":"spender","type":"address"},{"name":"value","type":"uint256"}],
  "outputs":[{"type":"bool"}]}
]"""


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--fork", metavar="RPC", help="also stream real test USDC on a fork")
    args = parser.parse_args()
    local()
    if args.fork:
        fork(args.fork)
    print()
    print("Every figure was what it should be.")


if __name__ == "__main__":
    main()
