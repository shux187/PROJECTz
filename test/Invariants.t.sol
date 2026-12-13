// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Test} from "forge-std/Test.sol";
import {Action} from "../src/Action.sol";
import {GovernanceReceiver} from "../src/GovernanceReceiver.sol";
import {GovernanceSender} from "../src/GovernanceSender.sol";
import {MockRouter} from "./mocks/MockRouter.sol";
import {Target} from "./mocks/Target.sol";

/// @notice Drives both sides at random: proposals, approvals, sends, deliveries in any order,
/// executions, retries, cancellations, a target that fails at times, a rogue governance's messages,
/// and time passing. Every move goes through try, so a move the contracts refuse is just skipped;
/// the invariants check that nothing runs that shouldn't.
contract Handler is Test {
    uint64 internal constant HOME = 16_015_286_601_757_825_753;
    uint64 internal constant REMOTE = 10_344_971_235_874_465_080;
    uint256 internal constant FEE = 0.001 ether;
    /// @dev Tags of the rogue's proposals start here, so they're told apart.
    uint256 public constant ROGUE = 1e9;

    GovernanceSender public immutable sender;
    GovernanceSender public immutable rogue;
    GovernanceReceiver public immutable receiver;
    MockRouter public immutable remoteRouter;
    Target public immutable target;
    address[3] internal voters;
    address public immutable guardian;

    /// @dev Every message sent, by either governance.
    bytes32[] public messages;
    /// @dev The proposal each message carries, tagged as its actions are.
    mapping(bytes32 messageId => uint256 tag) public tagOf;
    /// @dev Each tag's actions, so they can be executed.
    mapping(uint256 tag => Action[] actions) internal _actions;
    uint256 public executions;

    constructor(
        GovernanceSender sender_,
        GovernanceSender rogue_,
        GovernanceReceiver receiver_,
        MockRouter remoteRouter_,
        Target target_,
        address[3] memory voters_,
        address guardian_
    ) {
        sender = sender_;
        rogue = rogue_;
        receiver = receiver_;
        remoteRouter = remoteRouter_;
        target = target_;
        voters = voters_;
        guardian = guardian_;
        vm.deal(address(this), 1000 ether);
    }

    /// A voter proposes, and up to all three voters approve at once, so most proposals pass.
    function propose(uint256 voterSeed, uint8 approvers, bool withEther) external {
        uint256 tag = sender.proposalCount() + 1;
        Action[] storage actions = _actions[tag];
        actions.push(
            Action({target: address(target), value: withEther ? 1 wei : 0, data: abi.encodeCall(Target.hit, (tag))})
        );
        vm.prank(voters[voterSeed % 3]);
        try sender.propose(REMOTE, actions) {} catch {}
        for (uint256 i; i < approvers % 4; ++i) {
            vm.prank(voters[(voterSeed % 3 + i) % 3]);
            try sender.approve(tag) {} catch {}
        }
    }

    function approve(uint256 proposalSeed, uint256 voterSeed) external {
        uint256 count = sender.proposalCount();
        if (count == 0) return;
        vm.prank(voters[voterSeed % 3]);
        try sender.approve(proposalSeed % count + 1) {} catch {}
    }

    /// Sends a proposal's decision, and half the time CCIP delivers it at once; the rest arrive
    /// later, in any order.
    function send(uint256 proposalSeed, bool deliverNow) external {
        uint256 count = sender.proposalCount();
        if (count == 0) return;
        uint256 id = proposalSeed % count + 1;
        try sender.sendDecision{value: FEE}(id) returns (bytes32 messageId) {
            messages.push(messageId);
            tagOf[messageId] = id;
            if (deliverNow) remoteRouter.execute(messageId);
        } catch {}
    }

    /// The rogue governance's one voter, mallory, proposes, approves and sends at once.
    function sendRogue() external {
        address mallory = makeAddr("mallory");
        uint256 tag = ROGUE + rogue.proposalCount() + 1;
        Action[] storage actions = _actions[tag];
        actions.push(Action({target: address(target), value: 0, data: abi.encodeCall(Target.hit, (tag))}));
        vm.startPrank(mallory);
        uint256 id = rogue.propose(REMOTE, actions);
        rogue.approve(id);
        vm.stopPrank();
        bytes32 messageId = rogue.sendDecision{value: FEE}(id);
        messages.push(messageId);
        tagOf[messageId] = tag;
    }

    function deliver(uint256 messageSeed) external {
        if (messages.length == 0) return;
        try remoteRouter.execute(messages[messageSeed % messages.length]) {} catch {}
    }

    function execute(uint256 messageSeed) external {
        if (messages.length == 0) return;
        bytes32 messageId = messages[messageSeed % messages.length];
        try receiver.execute(messageId, _actions[tagOf[messageId]]) returns (bool ok) {
            if (ok) ++executions;
        } catch {}
    }

    function retry(uint256 messageSeed) external {
        if (messages.length == 0) return;
        bytes32 messageId = messages[messageSeed % messages.length];
        try receiver.retry(messageId, _actions[tagOf[messageId]]) returns (bool ok) {
            if (ok) ++executions;
        } catch {}
    }

    function cancel(uint256 messageSeed) external {
        if (messages.length == 0) return;
        vm.prank(guardian);
        try receiver.cancel(messages[messageSeed % messages.length]) {} catch {}
    }

    function setFailing(bool failing) external {
        target.setFailing(failing);
    }

    function wait(uint256 seconds_) external {
        vm.warp(block.timestamp + bound(seconds_, 1, 4 days));
    }

    function messageCount() external view returns (uint256) {
        return messages.length;
    }
}

contract InvariantsTest is Test {
    uint64 internal constant HOME = 16_015_286_601_757_825_753;
    uint64 internal constant REMOTE = 10_344_971_235_874_465_080;

    GovernanceSender internal sender;
    GovernanceSender internal rogue;
    GovernanceReceiver internal receiver;
    Target internal target;
    Handler internal handler;

    function setUp() public {
        vm.warp(1_700_000_000);
        MockRouter homeRouter = new MockRouter(HOME, 0.001 ether);
        MockRouter remoteRouter = new MockRouter(REMOTE, 0.001 ether);
        homeRouter.setRemote(REMOTE, remoteRouter);
        remoteRouter.setRemote(HOME, homeRouter);
        address[3] memory voters = [makeAddr("alice"), makeAddr("bob"), makeAddr("carol")];
        address[] memory list = new address[](3);
        (list[0], list[1], list[2]) = (voters[0], voters[1], voters[2]);
        sender = new GovernanceSender(homeRouter, list, 2, 3 days, 7 days, address(this));
        address guardian = makeAddr("guardian");
        receiver = new GovernanceReceiver(address(remoteRouter), HOME, address(sender), 2 days, guardian);
        sender.setReceiver(REMOTE, address(receiver));
        vm.deal(address(receiver), 100 ether);
        target = new Target();
        // A rogue governance on the same chain, with mallory its only voter, aims at the receiver.
        address[] memory rogueVoters = new address[](1);
        rogueVoters[0] = makeAddr("mallory");
        rogue = new GovernanceSender(homeRouter, rogueVoters, 1, 3 days, 7 days, address(this));
        rogue.setReceiver(REMOTE, address(receiver));
        handler = new Handler(sender, rogue, receiver, remoteRouter, target, voters, guardian);
        targetContract(address(handler));
    }

    /// Every decision runs at most once, and the target's hits are the executions counted.
    function invariant_eachDecisionRunsAtMostOnce() public view {
        uint256 proposals = sender.proposalCount();
        for (uint256 tag = 1; tag <= proposals; ++tag) {
            assertLe(target.hits(tag), 1);
        }
        assertEq(target.total(), handler.executions());
    }

    /// Nothing from the rogue governance ever runs, or is even taken in.
    function invariant_aStrangersDecisionNeverRuns() public view {
        uint256 count = handler.messageCount();
        for (uint256 i; i < count; ++i) {
            bytes32 messageId = handler.messages(i);
            uint256 tag = handler.tagOf(messageId);
            if (tag < handler.ROGUE()) continue;
            assertEq(target.hits(tag), 0);
            assertEq(uint8(receiver.decisionOf(messageId).status), uint8(GovernanceReceiver.Status.Unknown));
        }
    }

    /// What ran had passed, was sent, waited its delay and hadn't expired; what didn't run isn't
    /// marked executed; and nothing cancelled ran.
    function invariant_onlyPassedTimelyDecisionsRun() public view {
        uint256 count = handler.messageCount();
        for (uint256 i; i < count; ++i) {
            bytes32 messageId = handler.messages(i);
            uint256 tag = handler.tagOf(messageId);
            if (tag >= handler.ROGUE()) continue;
            GovernanceReceiver.Decision memory d = receiver.decisionOf(messageId);
            bool ran = target.hits(tag) == 1;
            assertEq(ran, d.status == GovernanceReceiver.Status.Executed);
            if (!ran) continue;
            GovernanceSender.Proposal memory p = sender.proposalOf(tag);
            assertGe(p.approvals, sender.quorum());
            assertTrue(p.sent);
            assertEq(d.proposalId, tag);
            assertGe(target.hitAt(tag), d.eta);
            assertLt(target.hitAt(tag), d.expiresAt);
            assertEq(d.expiresAt, p.expiresAt);
        }
    }

    /// A proposal is sent only once it passed, and arrives in one message at most.
    function invariant_sentProposalsPassed() public view {
        uint256 proposals = sender.proposalCount();
        for (uint256 id = 1; id <= proposals; ++id) {
            GovernanceSender.Proposal memory p = sender.proposalOf(id);
            if (p.sent) assertGe(p.approvals, sender.quorum());
            assertLe(p.approvals, sender.voterCount());
            bytes32 messageId = receiver.messageOfProposal(id);
            if (messageId != bytes32(0)) {
                assertTrue(p.sent);
                assertEq(handler.tagOf(messageId), id);
            }
        }
    }
}
