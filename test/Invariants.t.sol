// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Test} from "forge-std/Test.sol";
import {FairRaffle} from "../src/FairRaffle.sol";
import {MockCoordinator} from "../src/MockCoordinator.sol";

/// @notice Drives the raffle at random, for Foundry's invariant tests: players buy tickets, rounds
/// end and are drawn, VRF answers or doesn't, draws and rounds nobody draws are cancelled, and prizes
/// and refunds are taken. It keeps its own account of what the raffle owes each player, to check
/// against.
contract Handler is Test {
    FairRaffle internal raffle;
    MockCoordinator internal coordinator;
    address[3] internal players;
    uint256 internal price;

    /// @notice Each player's prizes, by the handler's own reckoning.
    mapping(address => uint256) public wonBy;
    /// @notice What each player paid in rounds that were cancelled, and hasn't taken back.
    mapping(address => uint256) public refundableTo;
    /// @notice The rounds that were cancelled.
    uint256[] public cancelledRounds;
    /// @notice The current round's pot, by the handler's own reckoning.
    uint256 public pot;
    /// @notice What the current round's players paid, to move to refundableTo if it's cancelled.
    mapping(uint256 round => mapping(address => uint256)) internal paidIn;

    constructor(FairRaffle raffle_, MockCoordinator coordinator_, address[3] memory players_) {
        raffle = raffle_;
        coordinator = coordinator_;
        players = players_;
        price = raffle.TICKET_PRICE();
    }

    function enter(uint256 who, uint256 tickets) external {
        address player = players[who % 3];
        tickets = bound(tickets, 1, 5);
        if (raffle.status() != FairRaffle.Status.Open || block.timestamp >= raffle.roundEnds()) return;
        (, uint256 purchases) = raffle.currentRound();
        if (purchases >= raffle.MAX_ENTRIES()) return;
        vm.prank(player);
        raffle.enter{value: tickets * price}(tickets);
        pot += tickets * price;
        paidIn[raffle.round()][player] += tickets * price;
    }

    function draw(uint256 wait) external {
        if (raffle.status() != FairRaffle.Status.Open) return;
        vm.warp(raffle.roundEnds() + bound(wait, 0, 1 days));
        raffle.draw();
    }

    function answer(uint256 word) external {
        if (raffle.status() != FairRaffle.Status.Drawing) return;
        uint256 r = raffle.round();
        (uint256 tickets,) = raffle.currentRound();
        uint256 ticket = raffle.pickWinner(word, tickets);
        address winner = holder(r, ticket);
        assertTrue(coordinator.fulfill(raffle.pendingRequest(), word));
        wonBy[winner] += pot;
        pot = 0;
    }

    /// @notice Cancels a draw VRF hasn't answered, once the timeout has passed since its request, or
    /// a round with tickets nobody has drawn, once the timeout has passed since it ended.
    function cancel(uint256 wait) external {
        bool drawing = raffle.status() == FairRaffle.Status.Drawing;
        (uint256 tickets,) = raffle.currentRound();
        if (!drawing && tickets == 0) return;
        uint256 due = (drawing ? raffle.requestedAt() : raffle.roundEnds()) + raffle.FULFIL_TIMEOUT();
        due += bound(wait, 0, 1 days);
        if (due > block.timestamp) vm.warp(due);
        uint256 r = raffle.round();
        raffle.cancel();
        cancelledRounds.push(r);
        for (uint256 p = 0; p < 3; p++) {
            refundableTo[players[p]] += paidIn[r][players[p]];
        }
        pot = 0;
    }

    function withdraw(uint256 who) external {
        address player = players[who % 3];
        if (raffle.prizes(player) == 0) return;
        vm.prank(player);
        raffle.withdraw(payable(player));
        wonBy[player] = 0;
    }

    /// @notice A refund of what a player paid in a cancelled round, by the handler's own reckoning.
    /// The invariants then check the raffle paid exactly that.
    function refund(uint256 who, uint256 which) external {
        if (cancelledRounds.length == 0) return;
        address player = players[who % 3];
        uint256 r = cancelledRounds[which % cancelledRounds.length];
        uint256 amount = paidIn[r][player];
        if (amount == 0) return;
        vm.prank(player);
        raffle.refund(r, payable(player));
        paidIn[r][player] = 0;
        refundableTo[player] -= amount;
    }

    /// @notice A late answer for any request: the raffle must ignore one it doesn't wait for.
    function lateAnswer(uint256 requestId, uint256 word) external {
        uint256 last = coordinator.lastRequestId();
        if (last == 0) return;
        requestId = bound(requestId, 1, last);
        if (raffle.status() == FairRaffle.Status.Drawing && requestId == raffle.pendingRequest()) return;
        assertTrue(coordinator.fulfill(requestId, word));
    }

    function holder(uint256 r, uint256 ticket) internal view returns (address) {
        (, uint256 purchases) = raffle.currentRound();
        for (uint256 i = 0; i < purchases; i++) {
            (address player, uint256 end) = raffle.entryOf(r, i);
            if (ticket < end) return player;
        }
        revert("no holder");
    }

    function playerAt(uint256 i) external view returns (address) {
        return players[i];
    }

    function cancelledCount() external view returns (uint256) {
        return cancelledRounds.length;
    }
}

contract InvariantsTest is Test {
    FairRaffle internal raffle;
    MockCoordinator internal coordinator;
    Handler internal handler;

    function setUp() public {
        coordinator = new MockCoordinator();
        raffle = new FairRaffle(coordinator, bytes32(0), 1, 3, 1_000_000, 0.01 ether, 1 days, 1 days, 20);
        address[3] memory players = [makeAddr("alice"), makeAddr("bob"), makeAddr("carol")];
        for (uint256 p = 0; p < 3; p++) {
            vm.deal(players[p], 1_000 ether);
        }
        handler = new Handler(raffle, coordinator, players);
        targetContract(address(handler));
    }

    /// @notice Tickets and prizes always balance: the raffle holds exactly what it owes, which is the
    /// current pot, the prizes not withdrawn and the refunds not taken.
    function invariant_tickets_and_prizes_always_balance() public view {
        uint256 prizes = 0;
        uint256 refunds = 0;
        for (uint256 p = 0; p < 3; p++) {
            address player = handler.playerAt(p);
            prizes += raffle.prizes(player);
            refunds += handler.refundableTo(player);
        }
        assertEq(address(raffle).balance, raffle.owed());
        assertEq(raffle.owed(), handler.pot() + prizes + refunds);
    }

    /// @notice Each player's prizes are what the handler worked out they won: the right winner,
    /// with the whole pot.
    function invariant_each_prize_goes_to_the_ticket_the_word_picked() public view {
        for (uint256 p = 0; p < 3; p++) {
            address player = handler.playerAt(p);
            assertEq(raffle.prizes(player), handler.wonBy(player));
        }
    }

    /// @notice While drawing, the raffle waits for exactly one request, the coordinator's latest.
    function invariant_a_draw_waits_for_one_request() public view {
        if (raffle.status() == FairRaffle.Status.Drawing) {
            assertEq(raffle.pendingRequest(), coordinator.lastRequestId());
            assertGt(raffle.pendingRequest(), 0);
        } else {
            assertEq(raffle.pendingRequest(), 0);
        }
    }
}
