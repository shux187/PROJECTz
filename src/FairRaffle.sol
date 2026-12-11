// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {IRandomness} from "./IRandomness.sol";

/// @title FairRaffle
/// @notice A raffle that draws its winner with Chainlink VRF. Tickets are bought with the
/// network's native token during a round. Once the round has ended, anyone can start the draw,
/// which asks VRF for a random word, and nobody can enter until it's answered. The word picks a
/// ticket with no modulo bias, and the whole pot is credited to the ticket's holder, who
/// withdraws it. A round that can't be drawn can be cancelled after a timeout, whether VRF never
/// answers its draw or the coordinator refuses to take it, and each player takes back what they
/// paid. Nothing is ever pushed to a player, so nobody can stop anyone else being paid, or the
/// next round starting. There's no owner, and the settings are checked when it's deployed.
/// @dev It follows Chainlink's VRF security advice: no input is taken once randomness has been
/// requested, randomness is never re-requested, the answer's callback can't revert for a
/// request it's waiting for, and only the coordinator can answer.
contract FairRaffle {
    /// @notice Where the current round stands.
    enum Status {
        Open,
        Drawing
    }

    /// @notice One purchase of tickets: tickets [the previous entry's end, end) are the player's.
    struct Entry {
        address player;
        uint256 end;
    }

    error OnlyCoordinator(address caller, address coordinator);
    error NotOpen();
    error RoundOver(uint256 time, uint256 roundEnds);
    error TooEarly(uint256 time, uint256 roundEnds);
    error NoTickets();
    error WrongPayment(uint256 sent, uint256 cost);
    error TooManyEntries(uint256 max);
    error NothingToCancel();
    error NotTimedOut(uint256 time, uint256 due);
    error NotCancelled(uint256 round);
    error NothingToPay();
    error TransferFailed(address to, uint256 amount);
    error BadSetUp(string why);

    /// @notice A player bought tickets in a round.
    event Entered(uint256 indexed round, address indexed player, uint256 tickets);
    /// @notice A new round started, taking entries until roundEnds.
    event Opened(uint256 indexed round, uint256 roundEnds);
    /// @notice A round ended with nobody in it, and started again.
    event Restarted(uint256 indexed round, uint256 roundEnds);
    /// @notice The draw asked VRF for a word.
    event DrawRequested(uint256 indexed round, uint256 requestId);
    /// @notice The word picked a ticket, and its holder won the pot.
    event Drawn(uint256 indexed round, address indexed winner, uint256 ticket, uint256 prize);
    /// @notice A round was cancelled, as VRF didn't answer its draw in time, or it wasn't drawn in
    /// time, so its players can take back what they paid. The request is 0 if it wasn't drawn.
    event Cancelled(uint256 indexed round, uint256 requestId);
    /// @notice A prize, or a refund, was paid.
    event Paid(address indexed account, address indexed to, uint256 amount);

    /// @notice VRF v2.5's tag for the first version of its extra arguments: the first four bytes of
    /// the hash, as Chainlink's VRFV2PlusClient defines it.
    // forge-lint: disable-next-line(unsafe-typecast)
    bytes4 public constant EXTRA_ARGS_V1_TAG = bytes4(keccak256("VRF ExtraArgsV1"));
    /// @notice The most blocks VRF v2.5's coordinator waits before answering: it refuses more.
    uint16 public constant MAX_CONFIRMATIONS = 200;
    /// @notice The least gas the answer can be given. A test shows it's enough for a round of
    /// ENTRIES_CAP purchases, with the raffle's storage cold, as it is when VRF answers.
    uint32 public constant MIN_CALLBACK_GAS = 200_000;
    /// @notice The most purchases a round can be set to take. The draw's binary search over them
    /// takes as many steps as the logarithm of their number, so even this many fit its gas.
    uint256 public constant ENTRIES_CAP = 10_000;
    /// @notice The shortest timeout. VRF answers within minutes, so this leaves it plenty of time.
    uint256 public constant MIN_FULFIL_TIMEOUT = 1 hours;
    /// @notice The longest a round can take entries, and the longest timeout, so no pot is held for
    /// long before it can be won or refunded, whatever VRF does.
    uint256 public constant MAX_PERIOD = 30 days;

    IRandomness public immutable COORDINATOR;
    bytes32 public immutable KEY_HASH;
    uint256 public immutable SUBSCRIPTION_ID;
    uint16 public immutable REQUEST_CONFIRMATIONS;
    uint32 public immutable CALLBACK_GAS_LIMIT;
    uint256 public immutable TICKET_PRICE;
    uint256 public immutable ROUND_LENGTH;
    uint256 public immutable FULFIL_TIMEOUT;
    uint256 public immutable MAX_ENTRIES;

    /// @notice The current round, from 0.
    uint256 public round;
    /// @notice Where the current round stands.
    Status public status;
    /// @notice When the current round stops taking entries, and can be drawn.
    uint256 public roundEnds;
    /// @notice The request the current round waits for, while drawing.
    uint256 public pendingRequest;
    /// @notice When the current round's draw was requested.
    uint256 public requestedAt;
    /// @notice Everything the raffle owes: the current pot, prizes not withdrawn, and refunds not
    /// taken. Its balance is never less.
    uint256 public owed;

    mapping(uint256 round => Entry[]) internal entries;
    /// @notice Whether a round was cancelled, so its players can take back what they paid.
    mapping(uint256 round => bool) public cancelled;
    /// @notice What each player paid in each round, until it's refunded.
    mapping(uint256 round => mapping(address player => uint256)) public paid;
    /// @notice What each winner has won and not yet withdrawn.
    mapping(address account => uint256) public prizes;

    /// @param coordinator Chainlink's VRF v2.5 coordinator, or a mock in tests.
    /// @param keyHash The gas lane to request randomness on.
    /// @param subscriptionId The VRF subscription that pays for requests, with this raffle as a consumer.
    /// @param requestConfirmations How many blocks VRF waits before answering, from 3 to 200.
    /// @param callbackGasLimit The gas VRF gives its answer, at least MIN_CALLBACK_GAS. The coordinator
    /// refuses a request for more than its own maximum.
    /// @param ticketPrice What a ticket costs, in wei.
    /// @param roundLength How long a round takes entries, in seconds, up to 30 days.
    /// @param fulfilTimeout How long after a draw is requested it can be cancelled, and how long after
    /// a round ends it can be cancelled if nobody has drawn it, in seconds: from an hour to 30 days.
    /// @param maxEntries The most purchases of tickets in a round, up to ENTRIES_CAP.
    constructor(
        IRandomness coordinator,
        bytes32 keyHash,
        uint256 subscriptionId,
        uint16 requestConfirmations,
        uint32 callbackGasLimit,
        uint256 ticketPrice,
        uint256 roundLength,
        uint256 fulfilTimeout,
        uint256 maxEntries
    ) {
        if (address(coordinator).code.length == 0) {
            revert BadSetUp("the coordinator isn't a contract");
        }
        if (requestConfirmations < 3) revert BadSetUp("VRF should wait at least 3 blocks");
        if (requestConfirmations > MAX_CONFIRMATIONS) revert BadSetUp("VRF waits at most 200 blocks");
        if (callbackGasLimit < MIN_CALLBACK_GAS) revert BadSetUp("the answer needs at least 200,000 gas");
        if (ticketPrice == 0) revert BadSetUp("a ticket must cost something");
        if (roundLength == 0) revert BadSetUp("a round must last some time");
        if (roundLength > MAX_PERIOD) revert BadSetUp("a round lasts at most 30 days");
        if (fulfilTimeout < MIN_FULFIL_TIMEOUT) revert BadSetUp("VRF must be given at least an hour");
        if (fulfilTimeout > MAX_PERIOD) revert BadSetUp("the timeout is at most 30 days");
        if (maxEntries == 0) revert BadSetUp("a round must take some entries");
        if (maxEntries > ENTRIES_CAP) revert BadSetUp("a round takes at most 10,000 purchases");
        COORDINATOR = coordinator;
        KEY_HASH = keyHash;
        SUBSCRIPTION_ID = subscriptionId;
        REQUEST_CONFIRMATIONS = requestConfirmations;
        CALLBACK_GAS_LIMIT = callbackGasLimit;
        TICKET_PRICE = ticketPrice;
        ROUND_LENGTH = roundLength;
        FULFIL_TIMEOUT = fulfilTimeout;
        MAX_ENTRIES = maxEntries;
        roundEnds = block.timestamp + roundLength;
    }

    /// @notice Buys tickets in the current round, paying exactly their price.
    function enter(uint256 tickets) external payable {
        if (status != Status.Open) revert NotOpen();
        if (block.timestamp >= roundEnds) revert RoundOver(block.timestamp, roundEnds);
        if (tickets == 0) revert NoTickets();
        uint256 cost = tickets * TICKET_PRICE;
        if (msg.value != cost) revert WrongPayment(msg.value, cost);
        uint256 r = round;
        Entry[] storage list = entries[r];
        uint256 count = list.length;
        if (count >= MAX_ENTRIES) revert TooManyEntries(MAX_ENTRIES);
        uint256 start = count == 0 ? 0 : list[count - 1].end;
        list.push(Entry({player: msg.sender, end: start + tickets}));
        paid[r][msg.sender] += cost;
        owed += cost;
        emit Entered(r, msg.sender, tickets);
    }

    /// @notice Starts the draw once the round has ended, asking VRF for a word. Anyone can call it.
    /// A round that ended with nobody in it just starts again. If the coordinator refuses the
    /// request, as it does for a raffle that isn't its subscription's consumer, the draw reverts, and
    /// the round stays open until it's drawn or cancelled.
    /// @return requestId The request VRF will answer, or 0 if the round started again.
    function draw() external returns (uint256 requestId) {
        if (status != Status.Open) revert NotOpen();
        if (block.timestamp < roundEnds) revert TooEarly(block.timestamp, roundEnds);
        if (entries[round].length == 0) {
            roundEnds = block.timestamp + ROUND_LENGTH;
            emit Restarted(round, roundEnds);
            return 0;
        }
        status = Status.Drawing;
        requestedAt = block.timestamp;
        requestId = COORDINATOR.requestRandomWords(
            IRandomness.RandomWordsRequest({
                keyHash: KEY_HASH,
                subId: SUBSCRIPTION_ID,
                requestConfirmations: REQUEST_CONFIRMATIONS,
                callbackGasLimit: CALLBACK_GAS_LIMIT,
                numWords: 1,
                // VRF v2.5's ExtraArgsV1, paying in LINK rather than the native token.
                extraArgs: abi.encodeWithSelector(EXTRA_ARGS_V1_TAG, false)
            })
        );
        pendingRequest = requestId;
        emit DrawRequested(round, requestId);
    }

    /// @notice VRF's answer, which only the coordinator can give. It never reverts for the request
    /// the round waits for, as VRF doesn't answer twice. An answer the round doesn't wait for,
    /// such as one for a cancelled draw, is ignored. So is one for request 0, which no coordinator
    /// gives: while the draw's request is being made, the round is drawing with no request yet, and
    /// nothing can answer it then.
    function rawFulfillRandomWords(uint256 requestId, uint256[] calldata words) external {
        if (msg.sender != address(COORDINATOR)) revert OnlyCoordinator(msg.sender, address(COORDINATOR));
        if (status != Status.Drawing || requestId == 0 || requestId != pendingRequest || words.length == 0) {
            return;
        }
        uint256 r = round;
        Entry[] storage list = entries[r];
        uint256 tickets = list[list.length - 1].end;
        uint256 ticket = pickWinner(words[0], tickets);
        address winner = list[holderOf(list, ticket)].player;
        uint256 prize = tickets * TICKET_PRICE;
        prizes[winner] += prize;
        emit Drawn(r, winner, ticket, prize);
        _nextRound();
    }

    /// @notice Cancels a round that hasn't been drawn in time, so its players can take back what
    /// they paid. Anyone can call it. A drawing round can be cancelled once VRF has had the timeout
    /// to answer, and an open round with tickets once the timeout has passed since it ended, as when
    /// the coordinator refuses its draw. That round's word was never asked for, so nobody knows who
    /// would have won. Randomness is never asked for again: a second request would let whoever could
    /// delay the first choose between two outcomes.
    function cancel() external {
        uint256 due;
        if (status == Status.Drawing) {
            due = requestedAt + FULFIL_TIMEOUT;
        } else {
            if (entries[round].length == 0) revert NothingToCancel();
            due = roundEnds + FULFIL_TIMEOUT;
        }
        if (block.timestamp < due) revert NotTimedOut(block.timestamp, due);
        cancelled[round] = true;
        emit Cancelled(round, pendingRequest);
        _nextRound();
    }

    /// @notice Pays the caller's prizes to `to`, which may be another address than the caller's, for
    /// a winner that can't take the native token itself.
    function withdraw(address payable to) external {
        uint256 amount = prizes[msg.sender];
        if (amount == 0) revert NothingToPay();
        prizes[msg.sender] = 0;
        _pay(to, amount);
    }

    /// @notice Pays back to `to` what the caller paid in a cancelled round.
    function refund(uint256 cancelledRound, address payable to) external {
        if (!cancelled[cancelledRound]) revert NotCancelled(cancelledRound);
        uint256 amount = paid[cancelledRound][msg.sender];
        if (amount == 0) revert NothingToPay();
        paid[cancelledRound][msg.sender] = 0;
        _pay(to, amount);
    }

    /// @notice The ticket a random word picks among `tickets`, each with the same chance. A word
    /// in the top `2**256 % tickets` values, the remainder that would favour the lowest tickets,
    /// is hashed again until it isn't, so the mapping has no modulo bias.
    function pickWinner(uint256 word, uint256 tickets) public pure returns (uint256) {
        if (tickets == 0) revert NoTickets();
        // 2**256 % tickets, worked out without 2**256: (2**256 - 1) % tickets + 1, mod tickets.
        uint256 remainder = (type(uint256).max % tickets + 1) % tickets;
        if (remainder != 0) {
            uint256 limit;
            unchecked {
                // 2**256 - remainder, the first value of the biased tail.
                limit = 0 - remainder;
            }
            while (word >= limit) {
                word = uint256(keccak256(abi.encode(word)));
            }
        }
        return word % tickets;
    }

    /// @notice How many tickets the current round has sold, and how many purchases it has had.
    function currentRound() external view returns (uint256 tickets, uint256 purchases) {
        Entry[] storage list = entries[round];
        purchases = list.length;
        tickets = purchases == 0 ? 0 : list[purchases - 1].end;
    }

    /// @notice A purchase in a round: who made it, and the end of its run of tickets.
    function entryOf(uint256 r, uint256 index) external view returns (address player, uint256 end) {
        Entry storage e = entries[r][index];
        return (e.player, e.end);
    }

    /// @notice The holder of a ticket in a round's purchases, by binary search.
    function holderOf(Entry[] storage list, uint256 ticket) internal view returns (uint256) {
        uint256 low = 0;
        uint256 high = list.length - 1;
        while (low < high) {
            uint256 mid = (low + high) / 2;
            if (list[mid].end > ticket) {
                high = mid;
            } else {
                low = mid + 1;
            }
        }
        return low;
    }

    function _nextRound() internal {
        round += 1;
        status = Status.Open;
        pendingRequest = 0;
        requestedAt = 0;
        roundEnds = block.timestamp + ROUND_LENGTH;
        emit Opened(round, roundEnds);
    }

    function _pay(address payable to, uint256 amount) internal {
        if (to == address(0)) revert TransferFailed(to, amount);
        owed -= amount;
        emit Paid(msg.sender, to, amount);
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert TransferFailed(to, amount);
    }
}
