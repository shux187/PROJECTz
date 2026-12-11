// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Actor, IPayroll, PayrollHarness, Stream} from "./PayrollHarness.sol";

/// Stateful properties for Echidna and Medusa, in assertion mode. Two employers pay two workers,
/// in up to eight streams, while the fuzzers move the clock on between calls. Each call opens,
/// tops up, withdraws from or cancels a stream, or has the wrong person try to, and asserts the
/// payroll did exactly what the model below says. Then it checks every stream: what it has earned
/// is what expected() gives, never goes down, and lies between what's withdrawn and what's funded;
/// its terms are stored as opened; it runs out at the first second its funds are all earned; and
/// the payroll holds exactly what it owes.
contract PayrollFuzz is PayrollHarness {
    /// What the harness knows of a stream, from the calls it made.
    struct Model {
        uint8 employer;
        uint8 worker;
        uint256 rate;
        uint256 start;
        uint256 cliff;
        uint256 funded;
        uint256 withdrawn;
        uint256 ended;
        bool cancelled;
        uint256 lastEarned;
    }

    uint256 internal constant MAX_STREAMS = 8;

    Actor[2] internal employers;
    Actor[2] internal workers;
    Actor internal immutable stranger;
    // Stream n is model[n - 1].
    Model[] internal model;
    uint256 internal paidIn;
    uint256 internal paidOut;

    // What the run has reached, which the canary in PayrollReach.sol checks.
    bool internal startedLater;
    bool internal paidAWorker;
    bool internal heldBackByACliff;
    bool internal ranDry;
    bool internal toppedUpADryStream;
    bool internal batchedThree;
    bool internal cancelledMidStream;
    bool internal refusedACancelledStream;
    bool internal refusedTooMuch;
    bool internal refusedABatch;
    bool internal refusedTheWrongPerson;

    constructor() {
        employers[0] = new Actor(address(payroll), token);
        employers[1] = new Actor(address(payroll), token);
        workers[0] = new Actor(address(payroll), token);
        workers[1] = new Actor(address(payroll), token);
        stranger = new Actor(address(payroll), token);
    }

    /// Funds of two kinds: up to a million of an 18-decimal token, or, one time in eight, close to
    /// the most a stream can hold, so that top ups are refused for being too much.
    function amountOf(uint256 raw, uint8 kind) internal pure returns (uint256) {
        if (kind % 8 == 7) return MAX_FUNDED - raw % 1e6;
        return 1 + raw % 1e24;
    }

    /// Rates of four kinds: up to a million units a second, under one unit a second, any at all,
    /// or one that pays the funds over up to a year.
    function rateOf(uint256 raw, uint8 kind, uint256 amount) internal pure returns (uint256) {
        uint256 k = (kind >> 3) % 4;
        if (k == 0) return 1 + raw % 1e24;
        if (k == 1) return 1 + raw % 1e18;
        if (k == 2) return raw == 0 ? 1 : raw;
        uint256 rate = amount * SCALE / (1 + raw % 365 days);
        return rate == 0 ? 1 : rate;
    }

    /// One of the streams opened so far, by its id.
    function pick(uint256 i) internal view returns (uint256 id, Model storage s) {
        id = i % model.length + 1;
        s = model[id - 1];
    }

    function earnedNow(Model storage s) internal view returns (uint256) {
        return expected(s.rate, s.start, s.cliff, s.funded, block.timestamp);
    }

    function fuzz_open(
        uint8 employer,
        uint8 worker,
        uint256 rawRate,
        uint256 rawAmount,
        uint32 delay,
        uint32 cliff,
        uint8 kind
    ) external {
        if (model.length >= MAX_STREAMS) return;
        uint256 amount = amountOf(rawAmount, kind);
        uint256 start = block.timestamp + delay % 30 days;
        Model memory m = Model(
            employer % 2, worker % 2, rateOf(rawRate, kind, amount), start, start + cliff % 60 days, amount, 0, 0, false, 0
        );
        opened(m, kind);
    }

    /// The employer opens the stream the model describes, which always goes through.
    function opened(Model memory m, uint8 kind) internal {
        Actor e = employers[m.employer];
        token.mint(address(e), m.funded);
        // A stream that starts now is opened with a start of 0 or of now, as it happens.
        uint256 given = m.start == block.timestamp && kind % 2 == 0 ? 0 : m.start;
        bytes memory call =
            abi.encodeCall(IPayroll.open, (address(workers[m.worker]), m.rate, given, m.cliff - m.start, m.funded));
        (bool ok, bytes memory out) = e.act(call);
        assert(ok && abi.decode(out, (uint256)) == model.length + 1);
        model.push(m);
        paidIn += m.funded;
        if (m.start != block.timestamp) startedLater = true;
        checkAll();
    }

    function fuzz_topUp(uint256 i, uint256 rawAmount, uint8 kind) external {
        if (model.length == 0) return;
        (uint256 id, Model storage s) = pick(i);
        uint256 amount = amountOf(rawAmount, kind);
        bool dry = !s.cancelled && block.timestamp >= s.cliff && earnedNow(s) == s.funded;
        Actor e = employers[s.employer];
        token.mint(address(e), amount);
        (bool ok,) = e.act(abi.encodeCall(IPayroll.top_up, (id, amount)));
        bool fits = s.funded + amount <= MAX_FUNDED;
        assert(ok == (!s.cancelled && fits));
        if (ok) {
            s.funded += amount;
            paidIn += amount;
            if (dry) toppedUpADryStream = true;
        } else if (s.cancelled) {
            refusedACancelledStream = true;
        } else {
            refusedTooMuch = true;
        }
        checkAll();
    }

    /// An employer tops up one to four of their streams in a batch, which may name one more than
    /// once. The payroll adds the amounts in order, and refuses the whole batch if one can't be.
    function fuzz_topUpMany(uint8 employer, uint256 seed, uint8 count, uint256 rawAmount) external {
        uint8 who = employer % 2;
        uint256[] memory theirs = new uint256[](model.length);
        uint256 n;
        for (uint256 k = 0; k < model.length; k++) {
            if (model[k].employer == who) theirs[n++] = k + 1;
        }
        if (n == 0) return;
        uint256 size = 1 + count % 4;
        uint256[] memory ids = new uint256[](size);
        uint256[] memory amounts = new uint256[](size);
        // What each stream would hold, taking the batch in order as the payroll does.
        uint256[] memory funded = new uint256[](model.length + 1);
        for (uint256 k = 0; k < model.length; k++) {
            funded[k + 1] = model[k].funded;
        }
        uint256 total;
        bool refused;
        for (uint256 j = 0; j < size; j++) {
            uint256 h = uint256(keccak256(abi.encode(rawAmount, j)));
            ids[j] = theirs[uint256(keccak256(abi.encode(seed, j))) % n];
            amounts[j] = amountOf(h, uint8(h >> 248));
            total += amounts[j];
            if (refused) continue;
            if (model[ids[j] - 1].cancelled || funded[ids[j]] + amounts[j] > MAX_FUNDED) {
                refused = true;
            } else {
                funded[ids[j]] += amounts[j];
            }
        }
        Actor e = employers[who];
        token.mint(address(e), total);
        uint256 before = token.balanceOf(address(e));
        (bool ok,) = e.act(abi.encodeCall(IPayroll.top_up_many, (ids, amounts)));
        assert(ok == !refused);
        if (ok) {
            assert(before - token.balanceOf(address(e)) == total);
            for (uint256 k = 0; k < model.length; k++) {
                model[k].funded = funded[k + 1];
            }
            paidIn += total;
            if (size >= 3) batchedThree = true;
        } else {
            assert(token.balanceOf(address(e)) == before);
            refusedABatch = true;
        }
        checkAll();
    }

    /// The worker withdraws, which always goes through, and is paid exactly what they're owed.
    function fuzz_withdraw(uint256 i) external {
        if (model.length == 0) return;
        (uint256 id, Model storage s) = pick(i);
        uint256 earned = earnedNow(s);
        assert(earned >= s.withdrawn);
        uint256 owed = earned - s.withdrawn;
        Actor w = workers[s.worker];
        uint256 before = token.balanceOf(address(w));
        (bool ok, bytes memory out) = w.act(abi.encodeCall(IPayroll.withdraw, (id)));
        assert(ok && abi.decode(out, (uint256)) == owed);
        assert(token.balanceOf(address(w)) - before == owed);
        s.withdrawn += owed;
        paidOut += owed;
        if (owed != 0) paidAWorker = true;
        // Held back: the stream would have paid something by now, but for its cliff.
        if (block.timestamp < s.cliff && expected(s.rate, s.start, s.start, s.funded, block.timestamp) != 0) {
            heldBackByACliff = true;
        }
        checkAll();
    }

    /// The employer cancels, which goes through unless the stream is cancelled already, and gets
    /// back exactly what the worker hasn't earned.
    function fuzz_cancel(uint256 i) external {
        if (model.length == 0) return;
        (uint256 id, Model storage s) = pick(i);
        uint256 earned = earnedNow(s);
        Actor e = employers[s.employer];
        uint256 before = token.balanceOf(address(e));
        (bool ok,) = e.act(abi.encodeCall(IPayroll.cancel, (id)));
        assert(ok == !s.cancelled);
        if (ok) {
            assert(token.balanceOf(address(e)) - before == s.funded - earned);
            paidOut += s.funded - earned;
            if (earned != 0 && earned < s.funded) cancelledMidStream = true;
            s.funded = earned;
            s.ended = block.timestamp;
            s.cancelled = true;
        } else {
            assert(token.balanceOf(address(e)) == before);
            refusedACancelledStream = true;
        }
        checkAll();
    }

    /// Someone other than the employer cancels or tops up, or other than the worker withdraws:
    /// it's refused.
    function fuzz_theWrongPerson(uint256 i, uint8 action, uint8 person) external {
        if (model.length == 0) return;
        (uint256 id, Model storage s) = pick(i);
        Actor[5] memory people = [employers[0], employers[1], workers[0], workers[1], stranger];
        Actor who = people[person % 5];
        uint8 a = action % 3;
        Actor rightful = a == 0 ? workers[s.worker] : employers[s.employer];
        if (address(who) == address(rightful)) return;
        token.mint(address(who), 1);
        bytes memory data = a == 0
            ? abi.encodeCall(IPayroll.withdraw, (id))
            : a == 1 ? abi.encodeCall(IPayroll.cancel, (id)) : abi.encodeCall(IPayroll.top_up, (id, 1));
        (bool ok,) = who.act(data);
        assert(!ok);
        refusedTheWrongPerson = true;
        checkAll();
    }

    /// Every stream against the model, and the payroll's tokens against what it owes.
    function checkAll() internal {
        uint256 owed;
        for (uint256 k = 0; k < model.length; k++) {
            checkStream(k + 1, model[k]);
            owed += model[k].funded - model[k].withdrawn;
        }
        assert(token.balanceOf(address(payroll)) == owed);
        assert(owed == paidIn - paidOut);
    }

    function checkStream(uint256 id, Model storage s) internal {
        uint256 earned = payroll.earned(id);
        assert(earned == earnedNow(s));
        assert(earned >= s.lastEarned);
        assert(s.withdrawn <= earned && earned <= s.funded);
        assert(payroll.withdrawable(id) == earned - s.withdrawn);
        s.lastEarned = earned;
        Stream memory stored = payroll.streams(id);
        assert(stored.employer == address(employers[s.employer]) && stored.worker == address(workers[s.worker]));
        assert(stored.rate == s.rate && stored.start == s.start && stored.cliff == s.cliff);
        assert(stored.funded == s.funded && stored.withdrawn == s.withdrawn);
        assert(stored.ended == s.ended && stored.cancelled == s.cancelled);
        uint256 runsOut = payroll.runs_out(id);
        if (s.cancelled) {
            assert(runsOut == s.ended);
            return;
        }
        // An open stream has funds, so runs out after it starts: at the first second they're all
        // earned, its cliff aside.
        assert(runsOut > s.start);
        assert(expected(s.rate, s.start, s.start, s.funded, runsOut) == s.funded);
        assert(expected(s.rate, s.start, s.start, s.funded, runsOut - 1) < s.funded);
        if (block.timestamp >= s.cliff && earned == s.funded) ranDry = true;
    }
}
