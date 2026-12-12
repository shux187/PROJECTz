// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Actor, IPayroll, PayrollHarness, Stream} from "./PayrollHarness.sol";

/// Properties of the payroll's compiled bytecode, for hevm. It proves the three check_ functions,
/// which scripts/properties.sh runs: a withdrawal pays exactly what withdrawable() says,
/// cancelling returns exactly what the worker hasn't earned, and a batch adds exactly its amounts.
/// Each also shows that valid terms are never refused.
///
/// The three unproven_ functions are properties too, which hevm 0.58.0 with Bitwuzla 0.9.1 can't
/// settle: that a stream earns what expected() says, which has the solver compare two ways of
/// working it out; that every unit goes to the worker or back to the employer, over a withdrawal,
/// a cancel and another withdrawal, which it doesn't settle in ten minutes; and that no one else
/// can act on a stream, where an unknown caller leads it to a jump it can't follow. They're kept
/// for a later hevm to try. The Hypothesis tests, Echidna and Medusa check each of them.
///
/// Each holds for four fixed streams, from the least rate and funds there can be to the most,
/// opened at any time below 2^40 seconds, after any delay below 2^32 seconds, with any cliff and at
/// any later time below 2^64 seconds, the widths of their parameters, and a batch's amounts and
/// whoever else calls are left unknown too. With a stream's rate or funds unknown as well, the
/// payroll's arithmetic would have the solver multiply and divide unknowns, which it can't settle
/// in any reasonable time. The Hypothesis tests, Echidna and Medusa try rates and funds of every
/// size.
///
/// The check_ functions hold the payroll to its own views, withdrawable() and earned(): that
/// earned() follows the specification is the first unproven_ property, so it rests on the
/// Hypothesis tests, Echidna and Medusa, not on a proof.
contract PayrollProofs is PayrollHarness {
    Actor internal immutable employer;
    Actor internal immutable worker;

    /// The rate that pays 3,000 units of a 6-decimal token a month of 30 days, as rate_for()
    /// works it out.
    uint256 internal constant MONTHLY = 1_157_407_407_407_407_407_407;

    constructor() {
        employer = new Actor(address(payroll), token);
        worker = new Actor(address(payroll), token);
    }

    /// hevm runs this contract's check_ functions as tests.
    function IS_TEST() external pure returns (bool) {
        return true;
    }

    /// The four streams, numbered 0 to 3, as a rate and funds: the least rate there is, 10^-18 of
    /// a unit a second, with the least funds, one unit, which last 10^18 seconds; 3,000 units of a
    /// 6-decimal token a month, with a month's pay; a unit a second with the most a stream can
    /// hold, which outlasts any time; and the most rate there is, which pays 1,000 units in the
    /// stream's first second.
    function oneOfTheStreams(uint8 which) internal pure returns (uint256 rate, uint128 amount) {
        if (which == 0) return (1, 1);
        if (which == 1) return (MONTHLY, 3_000e6);
        if (which == 2) return (1e18, type(uint128).max);
        return (type(uint256).max, 1_000e6);
    }

    /// Opens a stream from the employer to the worker at time `at`, starting `delay` seconds later,
    /// with its funds minted to the employer first, and asserts that it's opened: any terms with a
    /// rate and funds are valid, in these widths.
    function opened(uint40 at, uint256 rate, uint32 delay, uint64 cliff, uint128 amount)
        internal
        returns (uint256 id, uint256 start)
    {
        VM.warp(at);
        token.mint(address(employer), amount);
        start = uint256(at) + delay;
        (bool ok, bytes memory out) = employer.act(
            abi.encodeCall(IPayroll.open, (address(worker), rate, delay == 0 ? 0 : start, cliff, amount))
        );
        assert(ok && out.length == 32);
        id = abi.decode(out, (uint256));
    }

    /// The worker withdraws, which must go through.
    function withdrawn(uint256 id) internal returns (uint256 paid) {
        (bool ok, bytes memory out) = worker.act(abi.encodeCall(IPayroll.withdraw, (id)));
        assert(ok && out.length == 32);
        paid = abi.decode(out, (uint256));
    }

    /// Any stream, at any time from its opening on, has earned what expected() says.
    function unproven_aStreamEarnsAsSpecified(uint8 which, uint40 at, uint32 delay, uint64 cliff, uint64 t)
        external
    {
        if (which > 3 || t < at) return;
        (uint256 rate, uint128 amount) = oneOfTheStreams(which);
        (uint256 id, uint256 start) = opened(at, rate, delay, cliff, amount);
        VM.warp(t);
        assert(payroll.earned(id) == expected(rate, start, start + cliff, amount, t));
    }

    /// At any time, a withdrawal pays the worker exactly what withdrawable() said, and leaves
    /// nothing more to withdraw then.
    function check_aWithdrawalPaysExactlyWhatsWithdrawable(
        uint8 which,
        uint40 at,
        uint32 delay,
        uint64 cliff,
        uint64 t
    ) external {
        if (which > 3 || t < at) return;
        (uint256 rate, uint128 amount) = oneOfTheStreams(which);
        (uint256 id,) = opened(at, rate, delay, cliff, amount);
        VM.warp(t);
        uint256 owed = payroll.withdrawable(id);
        uint256 paid = withdrawn(id);
        assert(paid == owed && token.balanceOf(address(worker)) == owed);
        assert(token.balanceOf(address(payroll)) + owed == amount);
        assert(payroll.withdrawable(id) == 0);
    }

    /// At any time, cancelling goes through, returns to the employer exactly what the worker
    /// hasn't earned, as earned() said, and keeps the rest in the stream for the worker.
    function check_cancellingReturnsExactlyWhatsUnearned(
        uint8 which,
        uint40 at,
        uint32 delay,
        uint64 cliff,
        uint64 t
    ) external {
        if (which > 3 || t < at) return;
        (uint256 rate, uint128 amount) = oneOfTheStreams(which);
        (uint256 id,) = opened(at, rate, delay, cliff, amount);
        VM.warp(t);
        uint256 earned = payroll.earned(id);
        (bool ok,) = employer.act(abi.encodeCall(IPayroll.cancel, (id)));
        assert(ok);
        assert(token.balanceOf(address(employer)) + earned == amount);
        assert(token.balanceOf(address(payroll)) == earned);
        Stream memory s = payroll.streams(id);
        assert(s.funded == earned && s.withdrawn == 0 && s.ended == t && s.cancelled);
    }

    /// The worker withdraws at one time, the employer cancels at a later one and the worker
    /// withdraws again: each call goes through, and every unit paid in has gone to the worker or
    /// back to the employer, with nothing left in the payroll.
    function unproven_everyUnitGoesToTheWorkerOrBackToTheEmployer(
        uint8 which,
        uint40 at,
        uint32 delay,
        uint64 cliff,
        uint64 t1,
        uint64 t2
    ) external {
        if (which > 3 || t1 < at || t2 < t1) return;
        (uint256 rate, uint128 amount) = oneOfTheStreams(which);
        (uint256 id,) = opened(at, rate, delay, cliff, amount);
        VM.warp(t1);
        uint256 first = withdrawn(id);
        VM.warp(t2);
        (bool ok,) = employer.act(abi.encodeCall(IPayroll.cancel, (id)));
        assert(ok);
        uint256 second = withdrawn(id);
        assert(token.balanceOf(address(worker)) == first + second);
        assert(token.balanceOf(address(employer)) + first + second == amount);
        assert(token.balanceOf(address(payroll)) == 0);
    }

    /// A batch naming one stream twice and another once adds exactly each amount to its stream,
    /// and takes exactly their total from the employer.
    function check_aBatchAddsExactlyItsAmounts(uint128 a, uint128 b, uint128 c, uint128 d) external {
        if (a == 0 || b == 0 || c == 0 || d == 0) return;
        (uint256 first,) = opened(1_800_000_000, 1e18, 0, 0, a);
        (uint256 second,) = opened(1_800_000_000, 1e18, 0, 0, a);
        uint256 total = uint256(b) + c + d;
        token.mint(address(employer), total);
        uint256 before = token.balanceOf(address(employer));
        uint256[] memory ids = new uint256[](3);
        uint256[] memory amounts = new uint256[](3);
        (ids[0], ids[1], ids[2]) = (first, second, first);
        (amounts[0], amounts[1], amounts[2]) = (b, c, d);
        (bool ok,) = employer.act(abi.encodeCall(IPayroll.top_up_many, (ids, amounts)));
        uint256 firstFunded = payroll.streams(first).funded;
        uint256 secondFunded = payroll.streams(second).funded;
        if (uint256(a) + b + d > MAX_FUNDED || uint256(a) + c > MAX_FUNDED) {
            // Too much for either stream: the whole batch is refused, and nothing changes.
            assert(!ok && firstFunded == a && secondFunded == a);
            assert(token.balanceOf(address(employer)) == before);
            return;
        }
        assert(ok);
        assert(firstFunded == uint256(a) + b + d && secondFunded == uint256(a) + c);
        assert(before - token.balanceOf(address(employer)) == total);
    }

    /// Calls the payroll as `who`, and says whether the call went through. It copies nothing back.
    function calledAs(address who, bytes memory data) internal returns (bool ok) {
        address target = address(payroll);
        VM.prank(who);
        assembly {
            ok := call(gas(), target, 0, add(data, 0x20), mload(data), 0, 0)
        }
    }

    /// Whoever else calls, a stream can't be cancelled or topped up but by its employer, or
    /// withdrawn from but by its worker, and is left as it was. The rate and funds make no
    /// difference to who may act, so it's a month's pay.
    function unproven_noOneElseCanActOnAStream(address who) external {
        (uint256 id,) = opened(1_800_000_000, MONTHLY, 0, 0, 3_000e6);
        VM.warp(1_800_000_000 + 1 days);
        if (who != address(employer)) {
            assert(!calledAs(who, abi.encodeCall(IPayroll.cancel, (id))));
            assert(!calledAs(who, abi.encodeCall(IPayroll.top_up, (id, 1))));
        }
        if (who != address(worker)) {
            assert(!calledAs(who, abi.encodeCall(IPayroll.withdraw, (id))));
        }
        Stream memory s = payroll.streams(id);
        assert(s.funded == 3_000e6 && s.withdrawn == 0 && s.ended == 0 && !s.cancelled);
    }
}
