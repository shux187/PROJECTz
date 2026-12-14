// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Action} from "../../src/Action.sol";
import {GovernanceReceiver} from "../../src/GovernanceReceiver.sol";
import {GovernanceSender} from "../../src/GovernanceSender.sol";
import {MockRouter} from "../mocks/MockRouter.sol";
import {Target} from "../mocks/Target.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
}

/// @notice A voter: a contract, so the fuzzers need no cheat codes to act as one.
contract Voter {
    function propose(GovernanceSender sender, uint64 chain, Action[] calldata actions) external returns (uint256) {
        return sender.propose(chain, actions);
    }

    function approve(GovernanceSender sender, uint256 proposalId) external {
        sender.approve(proposalId);
    }
}

/// @title GovernanceProperties
/// @notice The harness Echidna and Medusa fuzz, in assertion mode. Each move says beforehand whether
/// the contracts should take it, and asserts they did exactly that: a decision runs if and only if
/// it's queued or failed from the governance's own vote, its delay has passed, and it hasn't
/// expired. checkAll asserts what must always hold. Voting lasts a day, decisions stay good three
/// days after it, and the delay is an hour, so a run of calls hours apart passes through them all.
contract GovernanceProperties {
    Vm internal constant VM = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    uint64 internal constant HOME = 16_015_286_601_757_825_753;
    uint64 internal constant REMOTE = 10_344_971_235_874_465_080;
    uint256 internal constant FEE = 0.001 ether;
    uint256 internal constant ROGUE = 1e9;

    MockRouter internal immutable remoteRouter;
    GovernanceSender internal immutable sender;
    GovernanceSender internal immutable rogue;
    GovernanceReceiver internal immutable receiver;
    Target internal immutable target;
    Voter[3] internal voters;

    bytes32[] internal messages;
    mapping(bytes32 messageId => uint256 tag) internal tagOf;
    mapping(uint256 tag => Action[] actions) internal actionsOf;

    constructor() {
        VM.deal(address(this), 1_000_000 ether);
        MockRouter homeRouter = new MockRouter(HOME, FEE);
        remoteRouter = new MockRouter(REMOTE, FEE);
        homeRouter.setRemote(REMOTE, remoteRouter);
        remoteRouter.setRemote(HOME, homeRouter);
        address[] memory list = new address[](3);
        for (uint256 i; i < 3; ++i) {
            voters[i] = new Voter();
            list[i] = address(voters[i]);
        }
        sender = new GovernanceSender(homeRouter, list, 2, 1 days, 3 days, address(this));
        receiver = new GovernanceReceiver(address(remoteRouter), HOME, address(sender), 1 hours, address(this));
        sender.setReceiver(REMOTE, address(receiver));
        address[] memory self = new address[](1);
        self[0] = address(this);
        rogue = new GovernanceSender(homeRouter, self, 1, 1 days, 3 days, address(this));
        rogue.setReceiver(REMOTE, address(receiver));
        target = new Target();
        (bool ok,) = address(receiver).call{value: 1000 ether}("");
        assert(ok);
    }

    // ---------------------------------------------------------------------------------------------
    // Moves
    // ---------------------------------------------------------------------------------------------

    /// A voter proposes one action, and up to three voters approve it.
    function propose(uint8 voterSeed, uint8 approvers, bool withEther) external {
        uint256 tag = sender.proposalCount() + 1;
        Action[] storage actions = actionsOf[tag];
        actions.push(
            Action({target: address(target), value: withEther ? 1 wei : 0, data: abi.encodeCall(Target.hit, (tag))})
        );
        uint256 first = voterSeed % 3;
        assert(voters[first].propose(sender, REMOTE, actions) == tag);
        for (uint256 i; i < approvers % 4; ++i) {
            voters[(first + i) % 3].approve(sender, tag);
        }
    }

    function approve(uint256 proposalSeed, uint8 voterSeed) external {
        uint256 count = sender.proposalCount();
        if (count == 0) return;
        uint256 id = proposalSeed % count + 1;
        Voter voter = voters[voterSeed % 3];
        bool open = block.timestamp < sender.proposalOf(id).deadline && !sender.hasApproved(id, address(voter));
        try voter.approve(sender, id) {
            assert(open);
        } catch {
            assert(!open);
        }
    }

    /// Sends a decision, which is taken only if it passed and wasn't sent or expired; half the time
    /// CCIP delivers it at once.
    function send(uint256 proposalSeed, bool deliverNow) external {
        uint256 count = sender.proposalCount();
        if (count == 0) return;
        uint256 id = proposalSeed % count + 1;
        bool passed = sender.stateOf(id) == GovernanceSender.State.Passed;
        GovernanceSender.Proposal memory p = sender.proposalOf(id);
        bool expected = !p.sent && p.approvals >= 2 && block.timestamp < p.expiresAt;
        assert(passed == expected);
        try sender.sendDecision{value: FEE}(id) returns (bytes32 messageId) {
            assert(passed);
            messages.push(messageId);
            tagOf[messageId] = id;
            if (deliverNow) _deliver(messageId);
        } catch {
            assert(!passed);
        }
    }

    /// The rogue governance proposes, approves and sends at once, to the same receiver.
    function sendRogue() external {
        uint256 tag = ROGUE + rogue.proposalCount() + 1;
        Action[] storage actions = actionsOf[tag];
        actions.push(Action({target: address(target), value: 0, data: abi.encodeCall(Target.hit, (tag))}));
        uint256 id = rogue.propose(REMOTE, actions);
        rogue.approve(id);
        bytes32 messageId = rogue.sendDecision{value: FEE}(id);
        messages.push(messageId);
        tagOf[messageId] = tag;
    }

    function deliver(uint256 messageSeed) external {
        if (messages.length == 0) return;
        _deliver(messages[messageSeed % messages.length]);
    }

    function execute(uint256 messageSeed) external {
        if (messages.length == 0) return;
        _run(messages[messageSeed % messages.length], false);
    }

    function retry(uint256 messageSeed) external {
        if (messages.length == 0) return;
        _run(messages[messageSeed % messages.length], true);
    }

    /// The guardian cancels a decision, which is taken only if it's queued or failed.
    function cancel(uint256 messageSeed) external {
        if (messages.length == 0) return;
        bytes32 messageId = messages[messageSeed % messages.length];
        // Only a queued or failed decision that hasn't expired can be cancelled.
        GovernanceReceiver.Decision memory d = receiver.decisionOf(messageId);
        bool expected = (d.status == GovernanceReceiver.Status.Queued || d.status == GovernanceReceiver.Status.Failed)
            && block.timestamp < d.expiresAt;
        try receiver.cancel(messageId) {
            assert(expected);
            assert(receiver.statusOf(messageId) == GovernanceReceiver.Status.Cancelled);
        } catch {
            assert(!expected);
        }
    }

    function setFailing(bool failing) external {
        target.setFailing(failing);
    }

    // ---------------------------------------------------------------------------------------------
    // What must always hold
    // ---------------------------------------------------------------------------------------------

    /// Each decision ran at most once; the rogue's never arrived; a decision is marked executed
    /// exactly when it ran; and what ran had passed, was sent, and ran between its delay and its
    /// expiry.
    function checkAll() external view {
        for (uint256 i; i < messages.length; ++i) {
            bytes32 messageId = messages[i];
            uint256 tag = tagOf[messageId];
            uint256 hits = target.hits(tag);
            assert(hits <= 1);
            GovernanceReceiver.Decision memory d = receiver.decisionOf(messageId);
            if (tag >= ROGUE) {
                assert(hits == 0 && d.status == GovernanceReceiver.Status.Unknown);
                continue;
            }
            assert((hits == 1) == (d.status == GovernanceReceiver.Status.Executed));
            if (hits == 1) {
                GovernanceSender.Proposal memory p = sender.proposalOf(tag);
                assert(p.sent && p.approvals >= 2);
                assert(target.hitAt(tag) >= d.eta && target.hitAt(tag) < d.expiresAt);
            }
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Internal
    // ---------------------------------------------------------------------------------------------

    /// CCIP delivers a message: the rogue's always fails, and ours, the first time, is taken.
    function _deliver(bytes32 messageId) internal {
        bool fresh = remoteRouter.stateOf(messageId) != MockRouter.State.SUCCESS;
        try remoteRouter.execute(messageId) returns (bool ok) {
            assert(ok == (tagOf[messageId] < ROGUE));
            assert(fresh);
            if (ok) {
                // Queued, unless it's too late to wait out its delay before it expires.
                GovernanceReceiver.Decision memory d = receiver.decisionOf(messageId);
                bool late = block.timestamp + receiver.delay() >= d.expiresAt;
                assert(
                    receiver.statusOf(messageId)
                        == (late ? GovernanceReceiver.Status.Expired : GovernanceReceiver.Status.Queued)
                );
            }
        } catch {
            assert(!fresh);
        }
    }

    /// Executes or retries a decision, which is taken only if it's in the right state, its delay
    /// has passed and it hasn't expired; then it runs, unless the target fails, when it's kept.
    function _run(bytes32 messageId, bool again) internal {
        uint256 tag = tagOf[messageId];
        GovernanceReceiver.Status from = again ? GovernanceReceiver.Status.Failed : GovernanceReceiver.Status.Queued;
        bool expected = receiver.statusOf(messageId) == from && block.timestamp >= receiver.decisionOf(messageId).eta;
        bool failing = target.failing();
        uint256 before = target.hits(tag);
        bool ok;
        if (again) {
            try receiver.retry(messageId, actionsOf[tag]) returns (bool ran) {
                ok = ran;
            } catch {
                assert(!expected);
                return;
            }
        } else {
            try receiver.execute(messageId, actionsOf[tag]) returns (bool ran) {
                ok = ran;
            } catch {
                assert(!expected);
                return;
            }
        }
        assert(expected);
        assert(ok == !failing);
        assert(target.hits(tag) == before + (ok ? 1 : 0));
        GovernanceReceiver.Status status = receiver.statusOf(messageId);
        assert(status == (ok ? GovernanceReceiver.Status.Executed : GovernanceReceiver.Status.Failed));
    }
}
