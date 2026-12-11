// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Test, Vm} from "forge-std/Test.sol";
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

/// @notice A coordinator that refuses every request, as Chainlink's does for a raffle that isn't its
/// subscription's consumer, with the same error.
contract RefusesRequests is IRandomness {
    error InvalidConsumer(uint256 subId, address consumer);

    function requestRandomWords(RandomWordsRequest calldata req) external view returns (uint256) {
        revert InvalidConsumer(req.subId, msg.sender);
    }
}

/// @notice The answer's gas, measured as VRF gives it, in a transaction of its own. setUp fills a
/// round with the most purchases a raffle can take and starts its draw, so when the test answers it,
/// the raffle's storage is cold and unchanged since, as it is in VRF's transaction.
contract TheAnswersGasTest is Test {
    FairRaffle internal raffle;
    MockCoordinator internal coordinator;
    uint256 internal requestId;

    function setUp() public {
        coordinator = new MockCoordinator();
        uint256 most = 10_000;
        raffle = new FairRaffle(coordinator, keccak256("a gas lane"), 42, 3, 200_000, 0.01 ether, 1 days, 1 days, most);
        assertEq(most, raffle.ENTRIES_CAP());
        assertEq(200_000, raffle.MIN_CALLBACK_GAS());
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        vm.deal(alice, 1_000 ether);
        vm.deal(bob, 1_000 ether);
        for (uint256 i = 0; i < most; i++) {
            uint256 tickets = 1 + i % 5;
            vm.prank(i % 2 == 0 ? alice : bob);
            raffle.enter{value: tickets * 0.01 ether}(tickets);
        }
        vm.warp(raffle.roundEnds());
        requestId = raffle.draw();
    }

    function test_the_least_gas_is_enough_for_the_most_purchases() public {
        // The largest word is in the biased tail, so it's hashed again, the longest way to a ticket.
        uint256[] memory words = new uint256[](1);
        words[0] = type(uint256).max;
        vm.cool(address(raffle));
        vm.prank(address(coordinator));
        raffle.rawFulfillRandomWords{gas: 200_000}(requestId, words);
        Vm.Gas memory used = vm.lastFrameGas();
        emit log_named_uint("The answer's gas, with 10,000 purchases", used.gasTotalUsed);
        // It was drawn, not ignored: the next round has started. It used less than three quarters
        // of the least gas a raffle can give it.
        assertEq(raffle.round(), 1);
        assertLt(used.gasTotalUsed, 150_000);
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
        // Each word picks its own ticket, so each run of tickets maps to its buyer, the first and
        // last of each included: words 0, 1 and 6 are alice's tickets, 2 to 4 bob's, and 5 carol's.
        address[7] memory holders = [alice, alice, bob, bob, bob, carol, alice];
        for (uint256 word = 0; word < 7; word++) {
            buy(alice, 2);
            buy(bob, 3);
            buy(carol, 1);
            buy(alice, 1);
            uint256 next = drawWhenDue();
            uint256 r = raffle.round();
            uint256 before = raffle.prizes(holders[word]);
            vm.expectEmit(address(raffle));
            emit FairRaffle.Drawn(r, holders[word], word, 7 * PRICE);
            assertTrue(coordinator.fulfill(next, word));
            assertEq(raffle.prizes(holders[word]), before + 7 * PRICE);
        }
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
        // The next round has nobody in it, so there's nothing to cancel.
        vm.expectRevert(FairRaffle.NothingToCancel.selector);
        raffle.cancel();
    }

    function test_a_round_the_coordinator_refuses_to_draw_is_cancelled_after_the_timeout() public {
        RefusesRequests refuses = new RefusesRequests();
        FairRaffle other = new FairRaffle(
            refuses, KEY_HASH, SUBSCRIPTION, CONFIRMATIONS, CALLBACK_GAS, PRICE, LENGTH, TIMEOUT, MAX_ENTRIES
        );
        vm.prank(alice);
        other.enter{value: 2 * PRICE}(2);
        vm.prank(bob);
        other.enter{value: PRICE}(1);
        uint256 ends = other.roundEnds();
        vm.warp(ends);
        // The draw fails with the coordinator's own error, and the round stays open.
        vm.expectRevert(abi.encodeWithSelector(RefusesRequests.InvalidConsumer.selector, SUBSCRIPTION, address(other)));
        other.draw();
        assertEq(uint256(other.status()), uint256(FairRaffle.Status.Open));
        assertEq(other.round(), 0);
        // A second before the timeout has passed since the round ended, cancelling is refused.
        uint256 due = ends + TIMEOUT;
        vm.warp(due - 1);
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.NotTimedOut.selector, due - 1, due));
        other.cancel();
        // At the timeout, anyone cancels it, naming no request, as none was made.
        vm.warp(due);
        vm.expectEmit(address(other));
        emit FairRaffle.Cancelled(0, 0);
        vm.expectEmit(address(other));
        emit FairRaffle.Opened(1, due + LENGTH);
        other.cancel();
        assertTrue(other.cancelled(0));
        // Each player takes back what they paid, and the raffle owes nothing.
        uint256 aliceBefore = alice.balance;
        vm.prank(alice);
        other.refund(0, payable(alice));
        assertEq(alice.balance, aliceBefore + 2 * PRICE);
        vm.prank(bob);
        other.refund(0, payable(bob));
        assertEq(other.owed(), 0);
        assertEq(address(other).balance, 0);
    }

    function test_an_undrawn_round_is_cancelled_only_with_tickets_and_after_the_timeout() public {
        // With nobody in it, a round has nothing to cancel, however long ago it ended.
        vm.warp(raffle.roundEnds() + TIMEOUT + 30 days);
        vm.expectRevert(FairRaffle.NothingToCancel.selector);
        raffle.cancel();
        // A round with tickets that anyone could draw, but nobody does, can be cancelled once the
        // timeout has passed since it ended, and not before.
        assertEq(raffle.draw(), 0);
        buy(alice, 3);
        uint256 due = raffle.roundEnds() + TIMEOUT;
        vm.warp(due - 1);
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.NotTimedOut.selector, due - 1, due));
        raffle.cancel();
        vm.warp(due);
        raffle.cancel();
        assertTrue(raffle.cancelled(0));
        assertEq(raffle.round(), 1);
        // No word was ever asked for.
        assertEq(coordinator.lastRequestId(), 0);
        vm.prank(alice);
        raffle.refund(0, payable(alice));
        assertEq(raffle.owed(), 0);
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

    function test_a_round_takes_no_more_than_its_most_purchases() public {
        for (uint256 i = 0; i < MAX_ENTRIES; i++) {
            buy(i % 2 == 0 ? alice : bob, 1 + i % 5);
        }
        vm.prank(carol);
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.TooManyEntries.selector, MAX_ENTRIES));
        raffle.enter{value: PRICE}(1);
        // The coordinator gives the answer only the gas the raffle asked for, and it's drawn.
        uint256 id = drawWhenDue();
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

    /// @notice The settings a raffle is deployed with, other than its coordinator, gas lane and
    /// subscription.
    struct Settings {
        uint16 confirmations;
        uint32 gas;
        uint256 price;
        uint256 length;
        uint256 timeout;
        uint256 entries;
    }

    function deploy(Settings memory s) internal returns (FairRaffle) {
        return new FairRaffle(
            coordinator, KEY_HASH, SUBSCRIPTION, s.confirmations, s.gas, s.price, s.length, s.timeout, s.entries
        );
    }

    function test_a_bad_set_up_is_refused() public {
        IRandomness noCode = IRandomness(makeAddr("not a contract"));
        vm.expectRevert(abi.encodeWithSelector(FairRaffle.BadSetUp.selector, "the coordinator isn't a contract"));
        new FairRaffle(noCode, KEY_HASH, SUBSCRIPTION, CONFIRMATIONS, CALLBACK_GAS, PRICE, LENGTH, TIMEOUT, MAX_ENTRIES);
        // Each setting just past its bound is refused.
        Settings[10] memory bad;
        string[10] memory why = [
            "VRF should wait at least 3 blocks",
            "VRF waits at most 200 blocks",
            "the answer needs at least 200,000 gas",
            "a ticket must cost something",
            "a round must last some time",
            "a round lasts at most 30 days",
            "VRF must be given at least an hour",
            "the timeout is at most 30 days",
            "a round must take some entries",
            "a round takes at most 10,000 purchases"
        ];
        for (uint256 i = 0; i < 10; i++) {
            bad[i] = Settings(CONFIRMATIONS, CALLBACK_GAS, PRICE, LENGTH, TIMEOUT, MAX_ENTRIES);
        }
        bad[0].confirmations = 2;
        bad[1].confirmations = 201;
        bad[2].gas = 199_999;
        bad[3].price = 0;
        bad[4].length = 0;
        bad[5].length = 30 days + 1;
        bad[6].timeout = 1 hours - 1;
        bad[7].timeout = 30 days + 1;
        bad[8].entries = 0;
        bad[9].entries = 10_001;
        for (uint256 i = 0; i < 10; i++) {
            vm.expectRevert(abi.encodeWithSelector(FairRaffle.BadSetUp.selector, why[i]));
            deploy(bad[i]);
        }
        // Each bound itself is taken.
        FairRaffle most = deploy(Settings(200, 200_000, 1, 30 days, 30 days, 10_000));
        assertEq(most.REQUEST_CONFIRMATIONS(), most.MAX_CONFIRMATIONS());
        assertEq(most.CALLBACK_GAS_LIMIT(), most.MIN_CALLBACK_GAS());
        assertEq(most.ROUND_LENGTH(), most.MAX_PERIOD());
        assertEq(most.FULFIL_TIMEOUT(), most.MAX_PERIOD());
        assertEq(most.MAX_ENTRIES(), most.ENTRIES_CAP());
        FairRaffle least = deploy(Settings(3, 200_000, 1, 1, 1 hours, 1));
        assertEq(least.FULFIL_TIMEOUT(), least.MIN_FULFIL_TIMEOUT());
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
