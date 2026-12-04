// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {FairRaffle} from "../../src/FairRaffle.sol";
import {MockCoordinator} from "../../src/MockCoordinator.sol";

/// @notice The cheat codes the properties use, which hevm answers.
interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function warp(uint256 time) external;
}

/// @notice A player, so each purchase has an address of its own.
contract Player {
    function enter(FairRaffle raffle, uint256 tickets) external payable {
        raffle.enter{value: msg.value}(tickets);
    }
}

/// @notice Properties hevm proves on the raffle's compiled bytecode, for every input. The
/// constructor sells a round of eight tickets, alice's 0 and 1, bob's 2 to 4, carol's 5 and alice's
/// 6 and 7, and starts its draw, so each property starts from a raffle waiting for VRF's answer.
/// Eight divides 2**256, so no word is in a biased tail, and every word is a ticket straight away.
///   bash scripts/symbolic.sh
contract RaffleSymbolic {
    Vm internal constant VM = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    uint256 internal constant PRICE = 1 ether;
    uint256 internal constant POT = 8 ether;

    MockCoordinator internal immutable coordinator;
    FairRaffle internal immutable raffle;
    Player internal immutable alice;
    Player internal immutable bob;
    Player internal immutable carol;
    uint256 internal immutable requestId;

    constructor() {
        VM.deal(address(this), 1_000 ether);
        coordinator = new MockCoordinator();
        raffle = new FairRaffle(coordinator, bytes32(0), 1, 3, 1_000_000, PRICE, 1 days, 1 days, 10);
        alice = new Player();
        bob = new Player();
        carol = new Player();
        alice.enter{value: 2 * PRICE}(raffle, 2);
        bob.enter{value: 3 * PRICE}(raffle, 3);
        carol.enter{value: PRICE}(raffle, 1);
        alice.enter{value: 2 * PRICE}(raffle, 2);
        VM.warp(raffle.roundEnds());
        requestId = raffle.draw();
    }

    /// @notice hevm runs this contract's check_ functions.
    function IS_TEST() external pure returns (bool) {
        return true;
    }

    /// @notice For every word VRF can answer with, its answer doesn't revert, the holder of the
    /// ticket the word picks wins the whole pot, nobody else wins anything, and the next round starts.
    function check_theWordsTicketHolderWinsThePot(uint256 word) external {
        uint256 ticket = word % 8;
        address winner = ticket < 2 || ticket > 5 ? address(alice) : ticket < 5 ? address(bob) : address(carol);
        assert(coordinator.fulfill(requestId, word));
        assert(raffle.prizes(winner) == POT);
        assert(raffle.prizes(address(alice)) + raffle.prizes(address(bob)) + raffle.prizes(address(carol)) == POT);
        assert(raffle.round() == 1);
        assert(raffle.status() == FairRaffle.Status.Open);
        assert(raffle.pendingRequest() == 0);
        assert(raffle.owed() == POT && address(raffle).balance == POT);
    }

    /// @notice An answer from anyone but the coordinator reverts, and changes nothing.
    function check_onlyTheCoordinatorCanAnswer(address caller, uint256 id, uint256 word) external {
        if (caller == address(coordinator)) return;
        uint256[] memory words = new uint256[](1);
        words[0] = word;
        VM.prank(caller);
        try raffle.rawFulfillRandomWords(id, words) {
            assert(false);
        } catch {}
        assertStillDrawing();
    }

    /// @notice An answer from the coordinator for another request, or with no words, is ignored:
    /// it doesn't revert, and changes nothing.
    function check_anAnswerTheRaffleDoesntWaitForIsIgnored(uint256 id, uint256 word, bool empty) external {
        if (id == requestId && !empty) return;
        uint256[] memory words = new uint256[](empty ? 0 : 1);
        if (!empty) words[0] = word;
        VM.prank(address(coordinator));
        raffle.rawFulfillRandomWords(id, words);
        assertStillDrawing();
    }

    /// @notice Once the draw has asked for a word, at any time and with any payment, nobody can
    /// enter, and the draw can't ask for another word.
    function check_noEntryAndNoSecondRequestWhileDrawing(uint256 tickets, uint256 value, uint256 time) external {
        VM.warp(time);
        try raffle.enter{value: value % 100 ether}(tickets) {
            assert(false);
        } catch {}
        try raffle.draw() returns (uint256) {
            assert(false);
        } catch {}
        assert(coordinator.lastRequestId() == requestId);
        assertStillDrawing();
    }

    /// @notice A word below the biased tail picks the ticket it leaves modulo the tickets, for every
    /// word and every number of tickets that leaves a tail: the rejection sampling never changes it.
    function check_aWordBelowTheTailPicksItsOwnResidue(uint256 word, uint256 tickets) external view {
        if (tickets == 0) return;
        uint256 remainder = (type(uint256).max % tickets + 1) % tickets;
        if (remainder == 0) return;
        uint256 limit;
        unchecked {
            limit = 0 - remainder;
        }
        if (word >= limit) return;
        assert(raffle.pickWinner(word, tickets) == word % tickets);
    }

    /// @notice When the tickets divide 2**256, as any power of two does, there's no tail, and every
    /// word picks the ticket it leaves modulo the tickets.
    function check_withNoTailEveryWordPicksItsOwnResidue(uint256 word, uint256 tickets) external view {
        if (tickets == 0) return;
        uint256 remainder = (type(uint256).max % tickets + 1) % tickets;
        if (remainder != 0) return;
        assert(raffle.pickWinner(word, tickets) == word % tickets);
    }

    /// @notice A word in the biased tail is never kept: it's hashed again, and when the hash is below
    /// the tail, it picks the hash's residue, for every word and every number of tickets. A hash in
    /// the tail too is hashed once more, which the unit tests show.
    function check_aWordInTheTailIsHashedAgain(uint256 word, uint256 tickets) external view {
        if (tickets == 0) return;
        uint256 remainder = (type(uint256).max % tickets + 1) % tickets;
        uint256 limit;
        unchecked {
            limit = 0 - remainder;
        }
        if (remainder == 0 || word < limit) return;
        uint256 again = uint256(keccak256(abi.encode(word)));
        if (again >= limit) return;
        assert(raffle.pickWinner(word, tickets) == again % tickets);
    }

    /// @notice The raffle is just as it was when the draw was requested.
    function assertStillDrawing() internal view {
        assert(raffle.status() == FairRaffle.Status.Drawing);
        assert(raffle.round() == 0);
        assert(raffle.pendingRequest() == requestId);
        (uint256 tickets, uint256 purchases) = raffle.currentRound();
        assert(tickets == 8 && purchases == 4);
        assert(raffle.prizes(address(alice)) + raffle.prizes(address(bob)) + raffle.prizes(address(carol)) == 0);
        assert(raffle.owed() == POT && address(raffle).balance == POT);
    }
}
