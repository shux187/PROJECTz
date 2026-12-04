// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Test} from "forge-std/Test.sol";
import {FairRaffle} from "../src/FairRaffle.sol";
import {IRandomness} from "../src/IRandomness.sol";
import {MockCoordinator} from "../src/MockCoordinator.sol";

/// @notice A player that's a contract which refuses the native token, as some wallets do.
contract RefusesEther {
    function enter(FairRaffle raffle, uint256 tickets) external payable {
        raffle.enter{value: msg.value}(tickets);
    }

    function withdraw(FairRaffle raffle, address payable to) external {
        raffle.withdraw(to);
    }
}

/// @notice A coordinator that answers during the request itself, before the raffle has the
/// request's identifier, naming request 0, which the raffle holds until then.
contract AnswersAtOnce is IRandomness {
    function requestRandomWords(RandomWordsRequest calldata) external returns (uint256) {
        FairRaffle(msg.sender).rawFulfillRandomWords(0, new uint256[](1));
        return 7;
    }
}

contract FairRaffleTest is Test {
    bytes32 internal constant KEY_HASH = keccak256("a gas lane");
    uint256 internal constant SUBSCRIPTION = 42;
    uint16 internal constant CONFIRMATIONS = 3;
    uint32 internal constant CALLBACK_GAS = 300_000;
    uint256 internal constant PRICE = 0.01 ether;
    uint256 internal constant LENGTH = 1 days;
    uint256 internal constant TIMEOUT = 1 days;
    uint256 internal constant MAX_ENTRIES = 100;

    MockCoordinator internal coordinator;
    FairRaffle internal raffle;
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");

    function setUp() public {
        coordinator = new MockCoordinator();
        raffle = new FairRaffle(
            coordinator, KEY_HASH, SUBSCRIPTION, CONFIRMATIONS, CALLBACK_GAS, PRICE, LENGTH, TIMEOUT, MAX_ENTRIES
        );
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        vm.deal(carol, 100 ether);
    }

    function buy(address who, uint256 tickets) internal {
        vm.prank(who);
        raffle.enter{value: tickets * PRICE}(tickets);
    }

    function drawWhenDue() internal returns (uint256 requestId) {
        vm.warp(raffle.roundEnds());
        requestId = raffle.draw();
    }

    function test_only_the_coordinator_can_fulfil_a_request() public {
        buy(alice, 1);
        uint256 id = drawWhenDue();
        uint256[] memory words = new uint256[](1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.OnlyCoordinator.selector, alice, address(coordinator)));
        raffle.rawFulfillRandomWords(id, words);
        assertEq(uint256(raffle.status()), uint256(FairRaffle.Status.Drawing));
        assertTrue(coordinator.fulfill(id, 0));
        assertEq(raffle.prizes(alice), PRICE);
    }

    function test_a_draw_before_it_is_due_is_refused() public {
        buy(alice, 1);
        uint256 due = raffle.roundEnds();
        vm.warp(due - 1);
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.TooEarly.selector, due - 1, due));
        raffle.draw();
        vm.warp(due);
        assertEq(raffle.draw(), 1);
    }

    function test_no_entry_is_taken_while_drawing() public {
        buy(alice, 1);
        uint256 due = raffle.roundEnds();
        // Once the round has ended, before the draw.
        vm.warp(due);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.RoundOver.selector, due, due));
        raffle.enter{value: PRICE}(1);
        // And while drawing.
        raffle.draw();
        vm.prank(bob);
        vm.expectRevert(FairRaffle.NotOpen.selector);
        raffle.enter{value: PRICE}(1);
        vm.expectRevert(FairRaffle.NotOpen.selector);
        raffle.draw();
    }

    function test_the_winner_is_the_holder_of_the_ticket_the_word_picks() public {
        buy(alice, 2); // tickets 0 and 1
        buy(bob, 3); // 2, 3 and 4
        buy(carol, 1); // 5
        buy(alice, 1); // 6
        uint256 id = drawWhenDue();
        // Below the biased tail, a word picks the ticket it leaves modulo the tickets sold.
        vm.expectEmit(address(raffle));
        emit FairRaffle.Drawn(0, bob, 4, 7 * PRICE);
        vm.expectEmit(address(raffle));
        emit FairRaffle.Opened(1, vm.getBlockTimestamp() + LENGTH);
        assertTrue(coordinator.fulfill(id, 7 * 1000 + 4));
        assertEq(raffle.prizes(bob), 7 * PRICE);
        assertEq(raffle.prizes(alice) + raffle.prizes(carol), 0);
        assertEq(raffle.round(), 1);
        assertEq(uint256(raffle.status()), uint256(FairRaffle.Status.Open));
        assertEq(raffle.roundEnds(), vm.getBlockTimestamp() + LENGTH);
        // Each run of tickets maps to its buyer, the first and last of each included.
        for (uint256 word = 0; word < 7; word++) {
            buy(alice, 2);
            buy(bob, 3);
            buy(carol, 1);
            buy(alice, 1);
            uint256 next = drawWhenDue();
            coordinator.fulfill(next, word);
        }
        // Words 0, 1 and 6 are alice's tickets, 2 to 4 bob's, and 5 carol's.
        assertEq(raffle.prizes(alice), 3 * 7 * PRICE);
        assertEq(raffle.prizes(bob), (1 + 3) * 7 * PRICE);
        assertEq(raffle.prizes(carol), 7 * PRICE);
    }

    function test_the_request_is_what_VRF_v2_5_expects() public {
        buy(alice, 1);
        uint256 id = drawWhenDue();
        (
            address consumer,
            bytes32 keyHash,
            uint256 subId,
            uint16 confirmations,
            uint32 gasLimit,
            uint32 numWords,
            bytes memory extraArgs
        ) = coordinator.requests(id);
        assertEq(consumer, address(raffle));
        assertEq(keyHash, KEY_HASH);
        assertEq(subId, SUBSCRIPTION);
        assertEq(confirmations, CONFIRMATIONS);
        assertEq(gasLimit, CALLBACK_GAS);
        assertEq(numWords, 1);
        // VRFV2PlusClient._argsToBytes(ExtraArgsV1({nativePayment: false})), as Chainlink encodes it.
        assertEq(extraArgs, abi.encodeWithSelector(bytes4(keccak256("VRF ExtraArgsV1")), false));
        assertEq(raffle.pendingRequest(), id);
        assertEq(raffle.requestedAt(), vm.getBlockTimestamp());
    }

    function test_the_winner_can_always_withdraw() public {
        buy(alice, 1);
        buy(bob, 1);
        uint256 id = drawWhenDue();
        coordinator.fulfill(id, 1);
        uint256 before = bob.balance;
        vm.prank(bob);
        raffle.withdraw(payable(bob));
        assertEq(bob.balance, before + 2 * PRICE);
        assertEq(raffle.prizes(bob), 0);
        assertEq(raffle.owed(), 0);
        assertEq(address(raffle).balance, 0);
        vm.prank(bob);
        vm.expectRevert(FairRaffle.NothingToPay.selector);
        raffle.withdraw(payable(bob));
        // Prizes from several rounds add up, and can be withdrawn to another address.
        for (uint256 i = 0; i < 3; i++) {
            buy(alice, 1);
            coordinator.fulfill(drawWhenDue(), 0);
        }
        vm.prank(alice);
        raffle.withdraw(payable(carol));
        assertEq(carol.balance, 100 ether + 3 * PRICE);
    }

    function test_a_contract_that_refuses_ether_blocks_nobody_else() public {
        RefusesEther wallet = new RefusesEther();
        vm.deal(address(wallet), 1 ether);
        wallet.enter{value: PRICE}(raffle, 1);
        buy(alice, 1);
        coordinator.fulfill(drawWhenDue(), 0); // ticket 0: the wallet's
        assertEq(raffle.prizes(address(wallet)), 2 * PRICE);
        // Nothing was pushed to it, so the next round started, and goes on without it.
        buy(alice, 1);
        buy(bob, 1);
        coordinator.fulfill(drawWhenDue(), 1);
        vm.prank(bob);
        raffle.withdraw(payable(bob));
        // It can't take its prize itself, and the prize stays owed to it.
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.TransferFailed.selector, address(wallet), 2 * PRICE));
        wallet.withdraw(raffle, payable(address(wallet)));
        assertEq(raffle.prizes(address(wallet)), 2 * PRICE);
        // But it can have it paid elsewhere.
        wallet.withdraw(raffle, payable(carol));
        assertEq(carol.balance, 100 ether + 2 * PRICE);
        assertEq(raffle.owed(), address(raffle).balance);
    }

    function test_a_round_with_nobody_in_it_starts_again() public {
        uint256 due = raffle.roundEnds();
        vm.warp(due + 5);
        vm.expectEmit(address(raffle));
        emit FairRaffle.Restarted(0, due + 5 + LENGTH);
        assertEq(raffle.draw(), 0);
        assertEq(raffle.round(), 0);
        assertEq(uint256(raffle.status()), uint256(FairRaffle.Status.Open));
        assertEq(coordinator.lastRequestId(), 0);
        buy(alice, 1);
    }

    function test_an_unanswered_draw_is_cancelled_after_the_timeout_and_refunded() public {
        buy(alice, 2);
        buy(bob, 3);
        buy(alice, 1);
        uint256 id = drawWhenDue();
        uint256 due = vm.getBlockTimestamp() + TIMEOUT;
        vm.warp(due - 1);
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.NotTimedOut.selector, due - 1, due));
        raffle.cancel();
        vm.warp(due);
        vm.expectEmit(address(raffle));
        emit FairRaffle.Cancelled(0, id);
        vm.expectEmit(address(raffle));
        emit FairRaffle.Opened(1, due + LENGTH);
        raffle.cancel();
        assertTrue(raffle.cancelled(0));
        assertEq(raffle.round(), 1);
        // A late answer to the cancelled request is ignored, without reverting.
        assertTrue(coordinator.fulfill(id, 3));
        assertEq(raffle.prizes(alice) + raffle.prizes(bob), 0);
        // Each player takes back exactly what they paid, once.
        uint256 aliceBefore = alice.balance;
        vm.prank(alice);
        raffle.refund(0, payable(alice));
        assertEq(alice.balance, aliceBefore + 3 * PRICE);
        vm.prank(alice);
        vm.expectRevert(FairRaffle.NothingToPay.selector);
        raffle.refund(0, payable(alice));
        vm.prank(bob);
        raffle.refund(0, payable(bob));
        assertEq(raffle.owed(), 0);
        assertEq(address(raffle).balance, 0);
        // A round that wasn't cancelled refunds nothing.
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.NotCancelled.selector, 1));
        raffle.refund(1, payable(alice));
        vm.expectRevert(FairRaffle.NotDrawing.selector);
        raffle.cancel();
    }

    function test_an_answer_the_round_doesnt_wait_for_is_ignored() public {
        buy(alice, 1);
        uint256 id = drawWhenDue();
        // Another request's answer, and an answer with no words.
        vm.startPrank(address(coordinator));
        raffle.rawFulfillRandomWords(id + 1, new uint256[](1));
        raffle.rawFulfillRandomWords(id, new uint256[](0));
        vm.stopPrank();
        assertEq(uint256(raffle.status()), uint256(FairRaffle.Status.Drawing));
        // More words than asked for: the first is used.
        uint256[] memory words = new uint256[](3);
        words[0] = 0;
        words[1] = 1;
        words[2] = 2;
        assertTrue(coordinator.fulfillWords(id, words));
        assertEq(raffle.prizes(alice), PRICE);
        // And once answered, a second answer is ignored too.
        assertTrue(coordinator.fulfill(id, 0));
        assertEq(raffle.prizes(alice), PRICE);
    }

    function test_an_answer_during_the_request_is_ignored() public {
        AnswersAtOnce early = new AnswersAtOnce();
        FairRaffle other = new FairRaffle(
            early, KEY_HASH, SUBSCRIPTION, CONFIRMATIONS, CALLBACK_GAS, PRICE, LENGTH, TIMEOUT, MAX_ENTRIES
        );
        vm.prank(alice);
        other.enter{value: PRICE}(1);
        vm.warp(other.roundEnds());
        assertEq(other.draw(), 7);
        // The round still waits for request 7, and nobody has won anything.
        assertEq(uint256(other.status()), uint256(FairRaffle.Status.Drawing));
        assertEq(other.pendingRequest(), 7);
        assertEq(other.round(), 0);
        assertEq(other.prizes(alice), 0);
    }

    function test_the_answer_fits_its_gas_with_the_most_entries() public {
        for (uint256 i = 0; i < MAX_ENTRIES; i++) {
            buy(i % 2 == 0 ? alice : bob, 1 + i % 5);
        }
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.TooManyEntries.selector, MAX_ENTRIES));
        raffle.enter{value: PRICE}(1);
        uint256 id = drawWhenDue();
        // The coordinator gives the answer only the gas the raffle asked for, and it's enough.
        assertTrue(coordinator.fulfill(id, type(uint256).max - 12345));
        assertEq(raffle.round(), 1);
    }

    function test_wrong_payments_are_refused() public {
        vm.startPrank(alice);
        vm.expectRevert(FairRaffle.NoTickets.selector);
        raffle.enter{value: 0}(0);
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.WrongPayment.selector, PRICE, 2 * PRICE));
        raffle.enter{value: PRICE}(2);
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.WrongPayment.selector, 3 * PRICE, 2 * PRICE));
        raffle.enter{value: 3 * PRICE}(2);
        // A count whose cost overflows is refused by the checked arithmetic.
        vm.expectRevert();
        raffle.enter{value: 0}(type(uint256).max);
        vm.stopPrank();
        // A prize isn't paid to the zero address, where it would be lost.
        buyAndWin(alice);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.TransferFailed.selector, address(0), PRICE));
        raffle.withdraw(payable(address(0)));
    }

    function buyAndWin(address who) internal {
        buy(who, 1);
        coordinator.fulfill(drawWhenDue(), 0);
    }

    function test_a_bad_set_up_is_refused() public {
        IRandomness noCode = IRandomness(makeAddr("not a contract"));
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.BadSetUp.selector, "the coordinator isn't a contract"));
        new FairRaffle(noCode, KEY_HASH, SUBSCRIPTION, 3, 1, 1, 1, 1, 1);
        string[6] memory why = [
            "VRF should wait at least 3 blocks",
            "the answer needs some gas",
            "a ticket must cost something",
            "a round must last some time",
            "VRF must be given some time to answer",
            "a round must take some entries"
        ];
        for (uint256 i = 0; i < 6; i++) {
            vm.expectRevert(abi.encodeWithSelector(FairRaffle.BadSetUp.selector, why[i]));
            new FairRaffle(
                coordinator,
                KEY_HASH,
                SUBSCRIPTION,
                i == 0 ? 2 : 3,
                i == 1 ? 0 : 1,
                i == 2 ? 0 : 1,
                i == 3 ? 0 : 1,
                i == 4 ? 0 : 1,
                i == 5 ? 0 : 1
            );
        }
    }

    function test_the_mapping_has_no_modulo_bias() public view {
        // 2**256 leaves a remainder of 1 when divided by 17, so plain modulo would give ticket 0 one
        // word more than the others: the largest word, 2**256 - 1, which leaves 0. It's the whole
        // biased tail, so it's hashed again instead, and its hash picks ticket 11.
        uint256 top = type(uint256).max;
        assertEq(top % 17, 0);
        uint256 again = uint256(keccak256(abi.encode(top)));
        assertEq(again % 17, 11);
        assertEq(raffle.pickWinner(top, 17), 11);
        assertEq(raffle.pickWinner(top - 1, 17), (top - 1) % 17);
        // A power of two divides 2**256, so there's no tail, and the largest word is kept.
        assertEq(raffle.pickWinner(top, 4), 3);
        // With 2**255 + 1 tickets, nearly half of all words are the tail, and each is hashed
        // until it isn't.
        uint256 half = (1 << 255) + 1;
        uint256 picked = raffle.pickWinner(top, half);
        assertLt(picked, half);
    }

    function testFuzz_a_word_picks_a_ticket_without_bias(uint256 word, uint256 tickets) public view {
        tickets = bound(tickets, 1, type(uint256).max);
        uint256 remainder = (type(uint256).max % tickets + 1) % tickets;
        uint256 picked = raffle.pickWinner(word, tickets);
        assertLt(picked, tickets);
        // Below the tail, the word's own residue, and the tail's start is whole cycles of tickets.
        if (remainder == 0) {
            assertEq(picked, word % tickets);
        } else {
            uint256 limit;
            unchecked {
                limit = 0 - remainder;
            }
            assertEq(limit % tickets, 0);
            if (word < limit) assertEq(picked, word % tickets);
        }
    }

    function testFuzz_with_no_tail_every_word_picks_its_own_residue(uint256 word, uint8 k) public view {
        // A power of two divides 2**256, so it leaves no tail, and no word is hashed again.
        uint256 tickets = uint256(1) << k;
        assertEq(raffle.pickWinner(word, tickets), word % tickets);
    }

    function test_no_tickets_is_refused_by_the_mapping() public {
        vm.expectRevert(FairRaffle.NoTickets.selector);
        raffle.pickWinner(1, 0);
    }

    function test_the_rounds_purchases_can_be_read() public {
        buy(alice, 2);
        buy(bob, 3);
        (uint256 tickets, uint256 purchases) = raffle.currentRound();
        assertEq(tickets, 5);
        assertEq(purchases, 2);
        (address player, uint256 end) = raffle.entryOf(0, 1);
        assertEq(player, bob);
        assertEq(end, 5);
        assertEq(raffle.paid(0, alice), 2 * PRICE);
    }
}
