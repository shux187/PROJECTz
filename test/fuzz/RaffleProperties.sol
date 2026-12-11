// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {FairRaffle} from "../../src/FairRaffle.sol";
import {MockCoordinator} from "../../src/MockCoordinator.sol";

/// @notice The cheat codes the harness uses, which Echidna and Medusa answer.
interface Vm {
    function deal(address account, uint256 balance) external;
    function warp(uint256 time) external;
}

/// @notice A player: a contract that buys tickets and takes its prizes and refunds, so each player
/// has an address of its own. The one made with refuses set refuses the native token, as some
/// wallets do, and has its prizes paid to the harness instead.
contract Player {
    FairRaffle internal immutable raffle;
    bool internal immutable refuses;

    constructor(FairRaffle raffle_, bool refuses_) {
        raffle = raffle_;
        refuses = refuses_;
    }

    function enter(uint256 tickets) external payable {
        raffle.enter{value: msg.value}(tickets);
    }

    function withdraw() external {
        raffle.withdraw(payable(refuses ? msg.sender : address(this)));
    }

    function refund(uint256 round) external {
        raffle.refund(round, payable(refuses ? msg.sender : address(this)));
    }

    receive() external payable {
        require(!refuses, "Player: refuses the native token");
    }
}

/// @notice Properties of the raffle for Echidna and Medusa, in assertion mode. Each function makes
/// one move, a purchase, a draw, VRF's answer, a late or forged answer, a cancellation, a
/// withdrawal or a refund, checks what it did, and then that the books balance: the raffle holds
/// exactly what it owes, which is the pot, the prizes not withdrawn and the refunds not taken, each
/// as the harness reckons it on its own. One more checks the mapping from words to tickets at the
/// edges of the biased tail.
///   echidna test/fuzz/RaffleProperties.sol --contract RaffleProperties --config echidna.yaml
///   medusa fuzz --config medusa.json
contract RaffleProperties {
    Vm internal constant VM = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    uint256 internal constant PRICE = 0.01 ether;
    uint256 internal constant MAX_ENTRIES = 20;

    MockCoordinator internal immutable coordinator;
    FairRaffle internal immutable raffle;
    Player[3] internal players;

    /// @notice The current round's pot, by the harness's own reckoning.
    uint256 internal pot;
    /// @notice Each player's prizes, and what each paid in rounds cancelled and not yet refunded.
    mapping(address player => uint256) internal won;
    mapping(address player => uint256) internal refundable;
    /// @notice What each player paid in each round, and the rounds cancelled.
    mapping(uint256 round => mapping(address player => uint256)) internal paidIn;
    uint256[] internal cancelledRounds;
    /// @notice How many draws asked VRF for a word: the coordinator must have had exactly as many.
    uint256 internal requests;

    constructor() {
        VM.deal(address(this), 1_000_000 ether);
        coordinator = new MockCoordinator();
        raffle = new FairRaffle(coordinator, bytes32(0), 1, 3, 1_000_000, PRICE, 1 days, 1 days, MAX_ENTRIES);
        for (uint256 p = 0; p < 3; p++) {
            players[p] = new Player(raffle, p == 2);
        }
    }

    /// @notice A purchase, taken exactly when the round is open, hasn't ended and has room.
    function enter(uint8 who, uint8 count) external {
        Player player = players[who % 3];
        uint256 tickets = 1 + uint256(count) % 5;
        uint256 cost = tickets * PRICE;
        (, uint256 purchases) = raffle.currentRound();
        bool open = raffle.status() == FairRaffle.Status.Open && block.timestamp < raffle.roundEnds();
        bool room = purchases < MAX_ENTRIES;
        try player.enter{value: cost}(tickets) {
            assert(open && room);
            pot += cost;
            paidIn[raffle.round()][address(player)] += cost;
        } catch {
            assert(!(open && room));
        }
        checkTheBooks();
    }

    /// @notice A draw: refused before the round has ended, and while drawing, so randomness is
    /// never asked for twice. Once the round has ended, it asks VRF for one word, or starts an empty
    /// round again. Time only moves forward.
    function draw(uint32 wait) external {
        uint256 ends = raffle.roundEnds();
        if (raffle.status() != FairRaffle.Status.Open || (wait % 4 == 0 && block.timestamp < ends)) {
            try raffle.draw() returns (uint256) {
                assert(false);
            } catch {}
            return;
        }
        VM.warp(later(ends) + uint256(wait) % 2 days);
        (uint256 tickets,) = raffle.currentRound();
        uint256 round = raffle.round();
        uint256 id;
        try raffle.draw() returns (uint256 requestId) {
            id = requestId;
        } catch {
            assert(false);
        }
        if (tickets == 0) {
            assert(id == 0 && raffle.status() == FairRaffle.Status.Open && raffle.round() == round);
            assert(raffle.roundEnds() == block.timestamp + 1 days);
        } else {
            requests += 1;
            assert(id == requests && raffle.pendingRequest() == id);
            assert(raffle.status() == FairRaffle.Status.Drawing && raffle.requestedAt() == block.timestamp);
        }
        checkTheBooks();
    }

    /// @notice VRF's answer to the request the round waits for: the holder of the ticket the word
    /// picks wins the whole pot, and the next round starts.
    function answer(uint256 word) external {
        if (raffle.status() != FairRaffle.Status.Drawing) return;
        uint256 round = raffle.round();
        (uint256 tickets, uint256 purchases) = raffle.currentRound();
        uint256 ticket = raffle.pickWinner(word, tickets);
        assert(ticket < tickets);
        address winner = holderOf(round, purchases, ticket);
        uint256 before = raffle.prizes(winner);
        assert(coordinator.fulfill(raffle.pendingRequest(), word));
        assert(raffle.prizes(winner) == before + pot);
        assert(raffle.round() == round + 1 && raffle.status() == FairRaffle.Status.Open);
        won[winner] += pot;
        pot = 0;
        checkTheBooks();
    }

    /// @notice A late answer to an earlier request, from the coordinator: ignored, without reverting.
    function lateAnswer(uint256 id, uint256 word) external {
        if (requests == 0) return;
        id = 1 + id % requests;
        if (raffle.status() == FairRaffle.Status.Drawing && id == raffle.pendingRequest()) return;
        uint256 round = raffle.round();
        FairRaffle.Status status = raffle.status();
        assert(coordinator.fulfill(id, word));
        assert(raffle.round() == round && raffle.status() == status);
        checkTheBooks();
    }

    /// @notice An answer from anyone but the coordinator: always refused.
    function forgedAnswer(uint256 id, uint256 word) external {
        uint256[] memory words = new uint256[](1);
        words[0] = word;
        try raffle.rawFulfillRandomWords(id, words) {
            assert(false);
        } catch {}
        checkTheBooks();
    }

    /// @notice A cancellation: refused for an open round with no tickets, and until the timeout has
    /// passed since the draw's request, or since the round ended if nobody has drawn it. Then the
    /// round's players can take back what they paid, and the next round starts. The harness moves
    /// time itself, to just before the timeout to see a cancellation refused, or past it.
    function cancel(uint32 wait) external {
        bool drawing = raffle.status() == FairRaffle.Status.Drawing;
        (uint256 tickets,) = raffle.currentRound();
        if (!drawing && tickets == 0) {
            try raffle.cancel() {
                assert(false);
            } catch {}
            return;
        }
        uint256 due = (drawing ? raffle.requestedAt() : raffle.roundEnds()) + raffle.FULFIL_TIMEOUT();
        if (wait % 4 == 0) {
            uint256 early = due - 1 - uint256(wait) % 1 hours;
            uint256 time = block.timestamp;
            if (early > time) {
                VM.warp(early);
                time = early;
            }
            if (time < due) {
                try raffle.cancel() {
                    assert(false);
                } catch {}
                return;
            }
        }
        VM.warp(later(due) + uint256(wait) % 2 days);
        uint256 round = raffle.round();
        try raffle.cancel() {}
        catch {
            assert(false);
        }
        assert(raffle.cancelled(round) && raffle.round() == round + 1 && raffle.status() == FairRaffle.Status.Open);
        cancelledRounds.push(round);
        for (uint256 p = 0; p < 3; p++) {
            refundable[address(players[p])] += paidIn[round][address(players[p])];
        }
        pot = 0;
        checkTheBooks();
    }

    /// @notice A withdrawal pays a player all their prizes, once. The player that refuses the
    /// native token has its prizes paid to the harness.
    function withdraw(uint8 who) external {
        Player player = players[who % 3];
        uint256 amount = raffle.prizes(address(player));
        try player.withdraw() {
            assert(amount > 0 && raffle.prizes(address(player)) == 0);
            won[address(player)] = 0;
        } catch {
            assert(amount == 0);
        }
        checkTheBooks();
    }

    /// @notice A refund pays back what a player paid in a cancelled round, by the harness's own
    /// reckoning, once. The books then show the raffle paid exactly that.
    function refund(uint8 who, uint8 which) external {
        if (cancelledRounds.length == 0) return;
        Player player = players[who % 3];
        uint256 round = cancelledRounds[which % cancelledRounds.length];
        uint256 amount = paidIn[round][address(player)];
        try player.refund(round) {
            assert(amount > 0 && raffle.paid(round, address(player)) == 0);
            paidIn[round][address(player)] = 0;
            refundable[address(player)] -= amount;
        } catch {
            assert(amount == 0);
        }
        checkTheBooks();
    }

    /// @notice The mapping from a word to a ticket, at the edges of the biased tail, for any number
    /// of tickets. The last word below the tail keeps its residue, and the tail's first and last
    /// words are hashed again, so each picks what its hash picks. With no tail, even the largest
    /// word keeps its residue. A random word almost never lands at a tail's edge, so the harness
    /// builds these words from the number of tickets.
    function tailEdges(uint256 tickets) external view {
        if (tickets == 0) return;
        uint256 top = type(uint256).max;
        uint256 remainder = (top % tickets + 1) % tickets;
        if (remainder == 0) {
            assert(raffle.pickWinner(top, tickets) == top % tickets);
            return;
        }
        uint256 limit;
        unchecked {
            limit = 0 - remainder;
        }
        assert(raffle.pickWinner(limit - 1, tickets) == (limit - 1) % tickets);
        assert(raffle.pickWinner(limit, tickets) == raffle.pickWinner(hashOf(limit), tickets));
        assert(raffle.pickWinner(top, tickets) == raffle.pickWinner(hashOf(top), tickets));
    }

    /// @notice The books balance, and each player's prizes are what the harness worked out.
    function checkTheBooks() internal view {
        uint256 prizes = 0;
        uint256 refunds = 0;
        for (uint256 p = 0; p < 3; p++) {
            address player = address(players[p]);
            assert(raffle.prizes(player) == won[player]);
            prizes += won[player];
            refunds += refundable[player];
        }
        assert(address(raffle).balance == raffle.owed());
        assert(raffle.owed() == pot + prizes + refunds);
        // A round draws exactly while it waits for a request, and every draw asked for one word.
        assert((raffle.status() == FairRaffle.Status.Drawing) == (raffle.pendingRequest() != 0));
        assert(coordinator.lastRequestId() == requests);
    }

    /// @notice The word a word in the tail is hashed to, as the raffle hashes it.
    function hashOf(uint256 word) internal pure returns (uint256) {
        return uint256(keccak256(abi.encode(word)));
    }

    /// @notice The later of a time and now, so the harness never moves time backwards.
    function later(uint256 time) internal view returns (uint256) {
        return time > block.timestamp ? time : block.timestamp;
    }

    /// @notice The holder of a ticket, found by walking the round's purchases.
    function holderOf(uint256 round, uint256 purchases, uint256 ticket) internal view returns (address) {
        for (uint256 i = 0; i < purchases; i++) {
            (address player, uint256 end) = raffle.entryOf(round, i);
            if (ticket < end) return player;
        }
        assert(false);
        return address(0);
    }

    /// @notice Lets refused prizes be paid here.
    receive() external payable {}
}
