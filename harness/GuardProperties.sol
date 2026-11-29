// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {GuardCode} from "./GuardCode.sol";

/// A Chainlink feed, or a sequencer uptime feed, whose every field the properties set, and which
/// can make latestRoundData() or decimals() revert. Each field has a whole storage slot, so a
/// symbolic checker reads it as it was written, with no packing to unpick.
contract Feed {
    uint256 internal roundId;
    int256 internal answer;
    uint256 internal startedAt;
    uint256 internal updatedAt;
    uint256 internal answeredInRound;
    uint256 internal feedDecimals;
    uint256 internal roundFails;
    uint256 internal decimalsFail;

    function set(
        uint80 roundId_,
        int256 answer_,
        uint256 startedAt_,
        uint256 updatedAt_,
        uint80 answeredInRound_,
        uint8 decimals_,
        bool roundFails_,
        bool decimalsFail_
    ) external {
        roundId = roundId_;
        answer = answer_;
        startedAt = startedAt_;
        updatedAt = updatedAt_;
        answeredInRound = answeredInRound_;
        feedDecimals = decimals_;
        roundFails = roundFails_ ? 1 : 0;
        decimalsFail = decimalsFail_ ? 1 : 0;
    }

    function decimals() external view returns (uint8) {
        require(decimalsFail == 0, "Feed: no decimals");
        return uint8(feedDecimals);
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        require(roundFails == 0, "Feed: failing");
        return (uint80(roundId), answer, startedAt, updatedAt, uint80(answeredInRound));
    }
}

/// The cheat code that sets the block's time, which hevm, Echidna and Medusa all answer.
interface Vm {
    function warp(uint256 time) external;
}

/// The guard's compiled bytecode, deployed beside two mock feeds, with a reference model of its
/// specification, expected(), and the realistic answers the fuzzers use. The properties are in
/// GuardProperties below, and the fuzzers' canary in GuardReach.sol.
abstract contract GuardHarness {
    Vm internal constant VM = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    uint256 internal constant MAX_AGE = 3600;
    uint256 internal constant GRACE = 3600;
    uint256 internal constant MIN_PRICE = 1e18; // a dollar, with eighteen decimals
    uint256 internal constant MAX_PRICE = 1e24; // a million

    // Why the guard refuses a price, as check() reports it.
    uint256 internal constant OK = 0;
    uint256 internal constant FEED_FAILED = 1;
    uint256 internal constant DECIMALS_FAILED = 2;
    uint256 internal constant UNFINISHED = 3;
    uint256 internal constant NOT_POSITIVE = 4;
    uint256 internal constant FROM_THE_FUTURE = 5;
    uint256 internal constant STALE = 6;
    uint256 internal constant OUT_OF_BOUNDS = 7;
    uint256 internal constant SEQUENCER_FAILED = 8;
    uint256 internal constant SEQUENCER_DOWN = 9;
    uint256 internal constant GRACE_PERIOD = 10;

    /// What the feed and the sequencer answer.
    struct Case {
        uint80 roundId;
        int256 answer;
        uint256 startedAt;
        uint256 updatedAt;
        uint80 answeredIn;
        uint8 decimals;
        bool roundFails;
        bool decimalsFail;
        int256 sequencerAnswer;
        uint256 sequencerStartedAt;
        bool sequencerFails;
    }

    Feed internal immutable feed;
    Feed internal immutable sequencer;
    address internal immutable guard;

    constructor() {
        feed = new Feed();
        sequencer = new Feed();
        bytes memory initcode = abi.encodePacked(
            GuardCode.INITCODE,
            abi.encode(address(feed), MAX_AGE, address(sequencer), GRACE, MIN_PRICE, MAX_PRICE)
        );
        address deployed;
        assembly {
            deployed := create(0, add(initcode, 0x20), mload(initcode))
        }
        require(deployed != address(0), "the guard wasn't deployed");
        guard = deployed;
    }

    /// An answer whose age, and whose sequencer's last change, are each up to two hours, either
    /// side of the maximum age and the grace period of an hour, and whose size for its decimals is
    /// up to twice the upper bound. Half the modes leave it at that. Each of the others makes one
    /// thing go wrong: the feed or its decimals fail, the sequencer feed fails or says it's down,
    /// the answer isn't positive, the round is carried over, the answer is from the future, or the
    /// decimals are over 18. So each of the guard's eleven verdicts comes up often, which the
    /// canary in GuardReach.sol checks.
    function nearNow(
        uint80 roundId,
        uint256 rawAnswer,
        uint16 updatedAgo,
        uint8 decimals,
        uint16 sequencerUpAgo,
        uint8 mode
    ) internal view returns (Case memory c) {
        uint256 time = block.timestamp;
        uint256 age = updatedAgo % 7201;
        uint256 upFor = sequencerUpAgo % 7201;
        uint8 d = decimals % 19;
        c.roundId = roundId;
        c.answeredIn = roundId;
        c.answer = int256(1 + rawAnswer % (2 * 10 ** (uint256(d) + 6)));
        c.updatedAt = time > age ? time - age : 0;
        c.startedAt = c.updatedAt;
        c.decimals = d;
        c.sequencerStartedAt = time > upFor ? time - upFor : 0;
        uint8 kind = mode % 16;
        if (kind == 8) {
            c.roundFails = true;
        } else if (kind == 9) {
            c.decimalsFail = true;
        } else if (kind == 10) {
            c.sequencerFails = true;
        } else if (kind == 11) {
            c.sequencerAnswer = 1;
        } else if (kind == 12) {
            c.answer = -int256(rawAnswer % 1e30);
        } else if (kind == 13) {
            if (roundId == 0) c.updatedAt = 0;
            else c.answeredIn = roundId - 1;
        } else if (kind == 14) {
            c.updatedAt = time + 1 + age % 120;
        } else if (kind == 15) {
            c.decimals = uint8(19 + decimals % 237);
        }
    }

    /// Sets both feeds to a case.
    function setFeeds(Case memory c) internal {
        feed.set(c.roundId, c.answer, c.startedAt, c.updatedAt, c.answeredIn, c.decimals, c.roundFails, c.decimalsFail);
        sequencer.set(1, c.sequencerAnswer, c.sequencerStartedAt, c.sequencerStartedAt, 1, 0, c.sequencerFails, false);
    }

    /// The verdict, worked out from the guard's specification, in its order: the sequencer first,
    /// then the feed's decimals, its round, the answer, its age and the bounds.
    function expected(Case memory c) internal view returns (uint256, uint256) {
        uint256 time = block.timestamp;
        if (
            c.sequencerFails || c.sequencerStartedAt == 0 || c.sequencerStartedAt > time
                || (c.sequencerAnswer != 0 && c.sequencerAnswer != 1)
        ) return (0, SEQUENCER_FAILED);
        if (c.sequencerAnswer == 1) return (0, SEQUENCER_DOWN);
        if (time - c.sequencerStartedAt <= GRACE) return (0, GRACE_PERIOD);
        if (c.decimalsFail || c.decimals > 18) return (0, DECIMALS_FAILED);
        if (c.roundFails) return (0, FEED_FAILED);
        if (c.updatedAt == 0 || c.answeredIn < c.roundId) return (0, UNFINISHED);
        if (c.answer <= 0) return (0, NOT_POSITIVE);
        if (c.updatedAt > time) return (0, FROM_THE_FUTURE);
        if (time - c.updatedAt > MAX_AGE) return (0, STALE);
        uint256 scale = scaleFor(c.decimals);
        uint256 answer = uint256(c.answer);
        if (answer > MAX_PRICE / scale) return (0, OUT_OF_BOUNDS);
        uint256 price;
        // At most MAX_PRICE, as just checked, so it can't overflow.
        unchecked {
            price = answer * scale;
        }
        if (price < MIN_PRICE) return (0, OUT_OF_BOUNDS);
        return (price, OK);
    }

    /// 10 ** (18 - decimals), from a table.
    function scaleFor(uint8 decimals) internal pure returns (uint256) {
        uint256[19] memory scales = [
            uint256(1e18), 1e17, 1e16, 1e15, 1e14, 1e13, 1e12, 1e11, 1e10, 1e9,
            1e8, 1e7, 1e6, 1e5, 1e4, 1e3, 1e2, 1e1, 1
        ];
        return scales[decimals];
    }
}

/// Properties of the guard's compiled bytecode, for any well-formed answer from its feed and its
/// sequencer's: check() and try_price() don't revert, price() reverts exactly when check() refuses,
/// sequencer_is_up() says whether the sequencer refuses, the four agree, and every verdict is the
/// one expected() gives. hevm proves the check_ property for every such answer and every block
/// time, and Echidna and Medusa fuzz both, in assertion mode.
contract GuardProperties is GuardHarness {
    /// hevm runs this contract's check_ functions as tests.
    function IS_TEST() external pure returns (bool) {
        return true;
    }

    /// Any answer at all, at any time: every field free, and the block's time too.
    function check_theGuardAnswersAsSpecified(Case memory c, uint256 time) external {
        VM.warp(time);
        c.decimals = oneOf(c.decimals);
        verify(c);
    }

    /// d itself. For hevm, each value from 0 to 18 is a path of its own, on which d is a constant,
    /// so it reasons about each scale as a number, rather than as a lookup in a table.
    function oneOf(uint8 d) internal pure returns (uint8) {
        for (uint8 k = 0; k <= 18; k++) {
            if (d == k) return k;
        }
        return d;
    }

    /// A realistic answer near the block's time, for the fuzzers, which a free 256-bit time would
    /// almost never be.
    function fuzz_anAnswerNearNow(
        uint80 roundId,
        uint256 rawAnswer,
        uint16 updatedAgo,
        uint8 decimals,
        uint16 sequencerUpAgo,
        uint8 mode
    ) external {
        verify(nearNow(roundId, rawAnswer, updatedAgo, decimals, sequencerUpAgo, mode));
    }

    function verify(Case memory c) internal {
        setFeeds(c);
        (uint256 wantPrice, uint256 wantStatus) = expected(c);

        (bool ok, bytes memory out) = guard.staticcall(abi.encodeWithSignature("check()"));
        assert(ok && out.length == 64);
        (uint256 price, uint256 status) = abi.decode(out, (uint256, uint256));
        assert(status == wantStatus && price == wantPrice);

        // The sequencer is up exactly when none of its three refusals applies.
        (ok, out) = guard.staticcall(abi.encodeWithSignature("sequencer_is_up()"));
        assert(ok && out.length == 32);
        bool sequencerRefuses =
            wantStatus == SEQUENCER_FAILED || wantStatus == SEQUENCER_DOWN || wantStatus == GRACE_PERIOD;
        assert(abi.decode(out, (bool)) == !sequencerRefuses);

        (ok, out) = guard.staticcall(abi.encodeWithSignature("try_price()"));
        assert(ok && out.length == 64);
        (uint256 taken, uint256 triedPrice) = abi.decode(out, (uint256, uint256));
        assert(taken == (wantStatus == OK ? 1 : 0) && triedPrice == wantPrice);

        (ok, out) = guard.staticcall(abi.encodeWithSignature("price()"));
        assert(ok == (wantStatus == OK));
        if (ok) assert(abi.decode(out, (uint256)) == wantPrice);
    }
}
