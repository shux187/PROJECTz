// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Script, console} from "forge-std/Script.sol";
import {StdCheats} from "forge-std/StdCheats.sol";
import {FairRaffle} from "../src/FairRaffle.sol";
import {IRandomness} from "../src/IRandomness.sol";
import {MockCoordinator} from "../src/MockCoordinator.sol";

/// @notice The parts of Chainlink's VRF v2.5 coordinator the fork demo reads or calls, as it's
/// deployed on Sepolia.
interface IVRFCoordinatorV2Plus is IRandomness {
    function createSubscription() external returns (uint256 subId);
    function addConsumer(uint256 subId, address consumer) external;
    function getSubscription(uint256 subId)
        external
        view
        returns (uint96 balance, uint96 nativeBalance, uint64 reqCount, address owner, address[] memory consumers);
    function pendingRequestExists(uint256 subId) external view returns (bool);
    function s_requestCommitments(uint256 requestId) external view returns (bytes32);
    function s_provingKeys(bytes32 keyHash) external view returns (bool exists, uint64 maxGas);
    function s_config()
        external
        view
        returns (
            uint16 minimumRequestConfirmations,
            uint32 maxGasLimit,
            bool reentrancyLock,
            uint32 stalenessSeconds,
            uint32 gasAfterPaymentCalculation,
            uint32 fulfillmentFlatFeeNativePPM,
            uint32 fulfillmentFlatFeeLinkDiscountPPM,
            uint8 nativePremiumPercentage,
            uint8 linkPremiumPercentage
        );
}

/// @notice LINK's ERC-677 transfer, which funds a VRF subscription.
interface ILinkToken {
    function transferAndCall(address to, uint256 value, bytes calldata data) external returns (bool);
}

/// @notice Shows the raffle at work, printing each step and checking each outcome, so the demo
/// fails if anything isn't as it says. Nothing is broadcast: both runs are simulations on this
/// machine, and the fork's changes never leave it.
///   forge script script/Demo.s.sol
///       a local chain, with the mock coordinator answering as VRF would;
///   forge script script/Demo.s.sol --sig "fork()" --fork-url <a Sepolia RPC>
///       a fork of Sepolia, with Chainlink's own VRF v2.5 coordinator taking the draw's request.
contract Demo is Script, StdCheats {
    uint256 internal constant PRICE = 0.01 ether;
    uint32 internal constant CALLBACK_GAS = 300_000;

    address internal constant SEPOLIA_COORDINATOR = 0x9DdfaCa8183c41ad55329BdeeD9F6A8d53168B1B;
    address internal constant SEPOLIA_LINK = 0x779877A7B0D9E8603169DdbD7836e478b4624789;
    bytes32 internal constant SEPOLIA_KEY_HASH = 0x787d74caea10b2b357790d5b5247c2f63d1d91572a9846f780606e4d953677ae;

    mapping(address => string) internal names;

    /// @notice The whole life of a raffle on a local chain: a round won and withdrawn, a round VRF
    /// never answers, cancelled and refunded, and a round nobody enters.
    function run() external {
        MockCoordinator coordinator = new MockCoordinator();
        FairRaffle raffle =
            new FairRaffle(coordinator, keccak256("a gas lane"), 1, 3, CALLBACK_GAS, PRICE, 1 days, 1 days, 50);
        address alice = player("alice");
        address bob = player("bob");
        address carol = player("carol");
        say("A raffle with tickets at 0.01 ether, rounds of a day, and a day for VRF to answer a draw.");

        buy(raffle, alice, 2);
        buy(raffle, bob, 3);
        buy(raffle, carol, 1);
        say("Round 0: alice buys tickets 0 and 1, bob 2 to 4, and carol 5. The pot is 0.06 ether.");
        try raffle.draw() returns (uint256) {
            revert("a draw before the round ended was taken");
        } catch {}
        say("A draw before the round ends is refused.");

        vm.warp(raffle.roundEnds());
        uint256 id = raffle.draw();
        (,,, uint16 confirmations, uint32 gasLimit, uint32 numWords,) = coordinator.requests(id);
        require(id == 1 && confirmations == 3 && gasLimit == CALLBACK_GAS && numWords == 1, "the request is wrong");
        say(
            string.concat(
                "The round ends, and anyone starts the draw: request ",
                vm.toString(id),
                " asks VRF for 1 word, after 3 blocks, with 300000 gas for the answer."
            )
        );
        vm.prank(bob);
        try raffle.enter{value: PRICE}(1) {
            revert("an entry was taken while drawing");
        } catch {}
        try raffle.draw() returns (uint256) {
            revert("randomness was asked for twice");
        } catch {}
        say("While it draws, bob can't buy another ticket, and nobody can ask VRF again.");
        vm.prank(carol);
        try raffle.rawFulfillRandomWords(id, words(7)) {
            revert("a forged answer was taken");
        } catch {}
        say("carol's own answer, with a word she likes, is refused: only the coordinator answers.");

        uint256 word = uint256(keccak256("the word VRF proved"));
        uint256 ticket = raffle.pickWinner(word, 6);
        require(coordinator.fulfill(id, word), "the answer reverted");
        address winner = ticket < 2 ? alice : ticket < 5 ? bob : carol;
        require(raffle.prizes(winner) == 6 * PRICE && raffle.round() == 1, "the wrong player won");
        say(
            string.concat(
                "VRF answers with a word that picks ticket ",
                vm.toString(ticket),
                ", so ",
                names[winner],
                " wins the pot of 0.06 ether, and round 1 starts."
            )
        );
        uint256 before = winner.balance;
        vm.prank(winner);
        raffle.withdraw(payable(winner));
        require(winner.balance == before + 6 * PRICE && raffle.prizes(winner) == 0, "the prize wasn't paid");
        say(string.concat(names[winner], " withdraws the prize: 0.06 ether."));

        buy(raffle, bob, 1);
        buy(raffle, carol, 4);
        say("Round 1: bob buys 1 ticket and carol 4.");
        vm.warp(raffle.roundEnds());
        uint256 unanswered = raffle.draw();
        vm.warp(vm.getBlockTimestamp() + 1 days - 1);
        try raffle.cancel() {
            revert("a draw was cancelled before its timeout");
        } catch {}
        vm.warp(vm.getBlockTimestamp() + 1);
        raffle.cancel();
        require(raffle.cancelled(1) && raffle.round() == 2, "the round wasn't cancelled");
        say(
            string.concat(
                "VRF doesn't answer request ",
                vm.toString(unanswered),
                ". A second before the day is up, cancelling is refused; at the day, anyone cancels round 1."
            )
        );
        require(coordinator.fulfill(unanswered, word), "the late answer reverted");
        require(raffle.prizes(bob) + raffle.prizes(carol) == 0 && raffle.round() == 2, "the late answer counted");
        say("Its answer comes late, and is ignored: nobody wins round 1.");
        refund(raffle, bob, 1, PRICE);
        refund(raffle, carol, 1, 4 * PRICE);
        say("bob takes back 0.01 ether and carol 0.04 ether, what each paid in round 1.");

        vm.warp(raffle.roundEnds());
        require(raffle.draw() == 0 && raffle.round() == 2, "an empty round was drawn");
        say("Round 2 ends with nobody in it, so the draw starts it again, without asking VRF.");

        uint256 top = type(uint256).max;
        uint256 rehashed = raffle.pickWinner(top, 17);
        require(rehashed == uint256(keccak256(abi.encode(top))) % 17, "the tail wasn't hashed again");
        require(raffle.pickWinner(top - 1, 17) == (top - 1) % 17, "a word below the tail moved");
        say(
            string.concat(
                "With 17 tickets, 2**256 leaves 1 over, so plain modulo would give ticket 0 one word more ",
                "than the rest: 2**256 - 1. That word is hashed again, and picks ticket ",
                vm.toString(rehashed),
                ", while the word below it keeps its own residue, ticket ",
                vm.toString((top - 1) % 17),
                "."
            )
        );
        require(raffle.owed() == 0 && address(raffle).balance == 0, "the books don't balance");
        say("The raffle owes nothing, and holds nothing.");
    }

    /// @notice A draw on a fork of Sepolia, with Chainlink's own coordinator taking the raffle's
    /// request and checking it as it would on Sepolia itself.
    function fork() external {
        require(block.chainid == 11155111, "run this on a fork of Sepolia, with --fork-url");
        IVRFCoordinatorV2Plus vrf = IVRFCoordinatorV2Plus(SEPOLIA_COORDINATOR);
        uint16 confirmations = describe(vrf);
        address owner = makeAddr("the subscription's owner");
        uint256 subId = subscribe(vrf, owner);
        FairRaffle raffle = new FairRaffle(
            IRandomness(address(vrf)), SEPOLIA_KEY_HASH, subId, confirmations, CALLBACK_GAS, PRICE, 1 days, 1 days, 50
        );
        vm.prank(owner);
        vrf.addConsumer(subId, address(raffle));
        (,,,, address[] memory consumers) = vrf.getSubscription(subId);
        require(consumers.length == 1 && consumers[0] == address(raffle), "the raffle isn't the consumer");
        say("The raffle is deployed with Chainlink's coordinator, and added as the subscription's consumer.");
        uint256 id = drawOnTheFork(vrf, raffle, subId);
        refuseAnotherTag(vrf, owner, subId, confirmations);
        answerOnTheFork(vrf, raffle, id);
        cancelWhatCantBeDrawn(vrf, subId, confirmations);
    }

    /// @notice What the coordinator on the fork requires, read from its own state.
    function describe(IVRFCoordinatorV2Plus vrf) internal view returns (uint16 minConfirmations) {
        uint32 maxGasLimit;
        (minConfirmations, maxGasLimit,,,,,,,) = vrf.s_config();
        (bool laneExists, uint64 maxGasPrice) = vrf.s_provingKeys(SEPOLIA_KEY_HASH);
        require(laneExists, "the gas lane isn't registered");
        say(
            string.concat(
                "A fork of Sepolia at block ",
                vm.toString(block.number),
                ". Chainlink's VRF v2.5 coordinator there waits at least ",
                vm.toString(minConfirmations),
                " blocks, gives an answer at most ",
                vm.toString(maxGasLimit),
                " gas, and has the gas lane registered, for gas prices up to ",
                vm.toString(maxGasPrice / 1 gwei),
                " gwei."
            )
        );
    }

    /// @notice A new subscription, funded with test LINK made on the fork.
    function subscribe(IVRFCoordinatorV2Plus vrf, address owner) internal returns (uint256 subId) {
        vm.startPrank(owner);
        subId = vrf.createSubscription();
        // Test LINK, given to the owner on the fork only.
        deal(SEPOLIA_LINK, owner, 5 ether);
        require(ILinkToken(SEPOLIA_LINK).transferAndCall(address(vrf), 5 ether, abi.encode(subId)), "no funding");
        vm.stopPrank();
        (uint96 balance,,,,) = vrf.getSubscription(subId);
        require(balance == 5 ether, "the subscription wasn't funded");
        say("A new subscription, funded with 5 test LINK made on the fork.");
    }

    /// @notice Two players buy tickets, and the draw's request goes to Chainlink's coordinator, which
    /// commits to answering exactly what the raffle asked for.
    function drawOnTheFork(IVRFCoordinatorV2Plus vrf, FairRaffle raffle, uint256 subId) internal returns (uint256 id) {
        buy(raffle, player("alice"), 1);
        buy(raffle, player("bob"), 3);
        vm.warp(raffle.roundEnds());
        id = raffle.draw();
        // What the coordinator stores for a request: its identifier, its block, the subscription, the
        // answer's gas, the number of words, the consumer and the extra arguments, hashed.
        bytes32 commitment = keccak256(
            abi.encode(
                id,
                block.number,
                subId,
                CALLBACK_GAS,
                uint32(1),
                address(raffle),
                abi.encodeWithSelector(raffle.EXTRA_ARGS_V1_TAG(), false)
            )
        );
        require(vrf.s_requestCommitments(id) == commitment, "the coordinator holds another request");
        require(vrf.pendingRequestExists(subId), "the request isn't pending");
        say(
            string.concat(
                "alice buys 1 ticket and bob 3. The draw's request is taken by Chainlink's coordinator, as request ",
                vm.toString(id),
                ". It has committed to answering the raffle with 1 word and 300000 gas, paid in LINK."
            )
        );
    }

    /// @notice The coordinator checks the extra arguments' tag, so the raffle's must be right.
    function refuseAnotherTag(IVRFCoordinatorV2Plus vrf, address owner, uint256 subId, uint16 confirmations) internal {
        address consumer = makeAddr("another consumer");
        vm.prank(owner);
        vrf.addConsumer(subId, consumer);
        vm.prank(consumer);
        try vrf.requestRandomWords(
            IRandomness.RandomWordsRequest({
                keyHash: SEPOLIA_KEY_HASH,
                subId: subId,
                requestConfirmations: confirmations,
                callbackGasLimit: CALLBACK_GAS,
                numWords: 1,
                extraArgs: abi.encodeWithSelector(bytes4(keccak256("VRF ExtraArgsV2")), false)
            })
        ) returns (
            uint256
        ) {
            revert("a request with the wrong tag was taken");
        } catch (bytes memory reason) {
            require(bytes4(reason) == bytes4(keccak256("InvalidExtraArgsTag()")), "refused for another reason");
        }
        say("The same request with another tag in its extra arguments is refused with InvalidExtraArgsTag().");
    }

    /// @notice Only Chainlink's node can prove a word for the gas lane, so the answer is given here
    /// from the coordinator's address, as the coordinator gives it once it has checked the proof.
    function answerOnTheFork(IVRFCoordinatorV2Plus vrf, FairRaffle raffle, uint256 id) internal {
        uint256 word = uint256(keccak256(abi.encode(block.number, "a word")));
        uint256 ticket = raffle.pickWinner(word, 4);
        vm.prank(address(vrf));
        raffle.rawFulfillRandomWords(id, words(word));
        (address first, uint256 firstEnd) = raffle.entryOf(0, 0);
        (address second,) = raffle.entryOf(0, 1);
        address winner = ticket < firstEnd ? first : second;
        require(raffle.prizes(winner) == 4 * PRICE && raffle.round() == 1, "the wrong player won");
        say(
            string.concat(
                "Given a word for request ",
                vm.toString(id),
                " from the coordinator's address, the raffle picks ticket ",
                vm.toString(ticket),
                ": ",
                names[winner],
                " wins 0.04 ether."
            )
        );
    }

    /// @notice A raffle the subscription doesn't have as a consumer: Chainlink's coordinator refuses
    /// its draw, so the round stays open. Once the timeout has passed since it ended, anyone cancels
    /// it, and its player takes back what they paid.
    function cancelWhatCantBeDrawn(IVRFCoordinatorV2Plus vrf, uint256 subId, uint16 confirmations) internal {
        FairRaffle stray = new FairRaffle(
            IRandomness(address(vrf)), SEPOLIA_KEY_HASH, subId, confirmations, CALLBACK_GAS, PRICE, 1 days, 1 days, 50
        );
        address carol = player("carol");
        buy(stray, carol, 2);
        vm.warp(stray.roundEnds());
        try stray.draw() returns (uint256) {
            revert("a draw for a raffle that isn't a consumer was taken");
        } catch (bytes memory reason) {
            require(
                bytes4(reason) == bytes4(keccak256("InvalidConsumer(uint256,address)")), "refused for another reason"
            );
        }
        require(stray.status() == FairRaffle.Status.Open && stray.round() == 0, "the round didn't stay open");
        vm.warp(stray.roundEnds() + 1 days - 1);
        try stray.cancel() {
            revert("a round was cancelled before its timeout");
        } catch {}
        vm.warp(stray.roundEnds() + 1 days);
        stray.cancel();
        require(stray.cancelled(0) && stray.round() == 1, "the round wasn't cancelled");
        refund(stray, carol, 0, 2 * PRICE);
        say(
            string.concat(
                "Another raffle, which isn't the subscription's consumer, can't draw: Chainlink's coordinator ",
                "refuses its request with InvalidConsumer, and the round stays open. A day after it ended, ",
                "anyone cancels it, and carol is refunded the 0.02 ether paid for 2 tickets."
            )
        );
    }

    function player(string memory name) internal returns (address account) {
        account = makeAddr(name);
        names[account] = name;
        vm.deal(account, 1 ether);
    }

    function buy(FairRaffle raffle, address who, uint256 tickets) internal {
        vm.prank(who);
        raffle.enter{value: tickets * PRICE}(tickets);
    }

    function refund(FairRaffle raffle, address who, uint256 round, uint256 amount) internal {
        uint256 before = who.balance;
        vm.prank(who);
        raffle.refund(round, payable(who));
        require(who.balance == before + amount, "the refund is wrong");
    }

    function words(uint256 word) internal pure returns (uint256[] memory list) {
        list = new uint256[](1);
        list[0] = word;
    }

    function say(string memory line) internal pure {
        console.log(line);
    }
}
