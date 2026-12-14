// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Action, MAX_ACTIONS, MAX_PAYLOAD} from "../src/Action.sol";
import {GovernanceReceiver} from "../src/GovernanceReceiver.sol";
import {GovernanceSender} from "../src/GovernanceSender.sol";
import {IAny2EVMMessageReceiver} from "../src/vendor/ccip/interfaces/IAny2EVMMessageReceiver.sol";
import {Client} from "../src/vendor/ccip/libraries/Client.sol";
import {Base} from "./Base.t.sol";
import {Reenterer, Target} from "./mocks/Target.sol";

contract GovernanceReceiverTest is Base {
    // ---------------------------------------------------------------------------------------------
    // Set-up
    // ---------------------------------------------------------------------------------------------

    function test_constructor_refusesBadSettings() public {
        address r = address(remoteRouter);
        address s = address(sender);
        vm.expectRevert(GovernanceReceiver.ZeroAddress.selector);
        new GovernanceReceiver(address(0), HOME, s, DELAY, guardian);
        vm.expectRevert(GovernanceReceiver.ZeroAddress.selector);
        new GovernanceReceiver(r, 0, s, DELAY, guardian);
        vm.expectRevert(GovernanceReceiver.ZeroAddress.selector);
        new GovernanceReceiver(r, HOME, address(0), DELAY, guardian);
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.NotAContract.selector, alice));
        new GovernanceReceiver(alice, HOME, s, DELAY, guardian);
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.BadDelay.selector, 1 hours - 1));
        new GovernanceReceiver(r, HOME, s, 1 hours - 1, guardian);
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.BadDelay.selector, 30 days + 1));
        new GovernanceReceiver(r, HOME, s, 30 days + 1, guardian);
    }

    function test_constructor_setsItUp() public view {
        assertEq(receiver.router(), address(remoteRouter));
        assertEq(receiver.sourceChain(), HOME);
        assertEq(receiver.sender(), address(sender));
        assertEq(receiver.delay(), DELAY);
        assertEq(receiver.guardian(), guardian);
        assertTrue(receiver.supportsInterface(type(IAny2EVMMessageReceiver).interfaceId));
        assertTrue(receiver.supportsInterface(type(IERC165).interfaceId));
        assertFalse(receiver.supportsInterface(0xdeadbeef));
        assertEq(uint8(receiver.statusOf(bytes32(0))), uint8(GovernanceReceiver.Status.Unknown));
    }

    // ---------------------------------------------------------------------------------------------
    // The plan's tests
    // ---------------------------------------------------------------------------------------------

    /// A passed vote runs on the other chain.
    function test_aPassedVoteRunsOnTheOtherChain() public {
        Action[] memory actions = _hit(42);
        uint256 id = _pass(actions);
        bytes32 messageId = _send(id);
        uint64 expiresAt = sender.proposalOf(id).expiresAt;
        vm.expectEmit(address(receiver));
        emit GovernanceReceiver.DecisionQueued(
            messageId, id, uint64(block.timestamp) + DELAY, expiresAt, abi.encode(actions)
        );
        assertTrue(remoteRouter.execute(messageId));
        GovernanceReceiver.Decision memory d = receiver.decisionOf(messageId);
        assertEq(d.proposalId, id);
        assertEq(d.actionsHash, keccak256(abi.encode(actions)));
        assertEq(d.actionsHash, receiver.hashActions(actions));
        assertEq(d.eta, block.timestamp + DELAY);
        assertEq(d.expiresAt, expiresAt);
        assertEq(receiver.messageOfProposal(id), messageId);
        _wait();
        vm.prank(mallory); // Anyone may carry it out.
        vm.expectEmit(address(receiver));
        emit GovernanceReceiver.DecisionExecuted(messageId, id);
        assertTrue(receiver.execute(messageId, actions));
        assertEq(target.hits(42), 1);
        assertEq(target.hitAt(42), block.timestamp);
        assertEq(uint8(receiver.statusOf(messageId)), uint8(GovernanceReceiver.Status.Executed));
    }

    /// Nothing runs before its delay.
    function test_nothingRunsBeforeItsDelay() public {
        Action[] memory actions = _hit(1);
        bytes32 messageId = _queue(actions);
        uint64 eta = receiver.decisionOf(messageId).eta;
        vm.warp(eta - 1);
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.TooEarly.selector, messageId, eta));
        receiver.execute(messageId, actions);
        vm.warp(eta);
        assertTrue(receiver.execute(messageId, actions));
        assertEq(target.hits(1), 1);
    }

    /// A decision from a stranger is refused: not through the router, from another chain, or from
    /// another contract.
    function test_aStrangersDecisionIsRefused() public {
        Action[] memory actions = _hit(1);
        Client.Any2EVMMessage memory m = _forged(keccak256("m"), HOME, abi.encode(address(sender)), 1, actions);
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.InvalidRouter.selector, mallory));
        receiver.ccipReceive(m);

        m.sourceChainSelector = REMOTE;
        vm.prank(address(remoteRouter));
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.UnknownSender.selector, REMOTE, m.sender));
        receiver.ccipReceive(m);

        m.sourceChainSelector = HOME;
        m.sender = abi.encode(mallory);
        vm.prank(address(remoteRouter));
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.UnknownSender.selector, HOME, m.sender));
        receiver.ccipReceive(m);

        m.sender = abi.encodePacked(address(sender));
        vm.prank(address(remoteRouter));
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.UnknownSender.selector, HOME, m.sender));
        receiver.ccipReceive(m);
    }

    /// A whole other governance on the home chain, with mallory its only voter, sends through the
    /// real lane: CCIP delivers it, and the receiver refuses it, so the message fails.
    function test_aStrangersSenderOnTheSameChainIsRefused() public {
        address[] memory voters = new address[](1);
        voters[0] = mallory;
        GovernanceSender rogue = new GovernanceSender(homeRouter, voters, 1, VOTING, VALIDITY, mallory);
        vm.startPrank(mallory);
        rogue.setReceiver(REMOTE, address(receiver));
        uint256 id = rogue.propose(REMOTE, _hit(666));
        rogue.approve(id);
        bytes32 messageId = rogue.sendDecision{value: FEE}(id);
        vm.stopPrank();
        assertFalse(remoteRouter.execute(messageId), "the receiver refuses it");
        assertEq(uint8(receiver.statusOf(messageId)), uint8(GovernanceReceiver.Status.Unknown));
        assertEq(receiver.messageOfProposal(id), bytes32(0));
    }

    /// A cancelled decision never runs.
    function test_aCancelledDecisionNeverRuns() public {
        Action[] memory actions = _hit(1);
        bytes32 messageId = _queue(actions);
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.NotGuardian.selector, mallory));
        receiver.cancel(messageId);
        vm.prank(guardian);
        vm.expectEmit(address(receiver));
        emit GovernanceReceiver.DecisionCancelled(messageId, 1, guardian);
        receiver.cancel(messageId);
        _wait();
        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceReceiver.WrongStatus.selector, messageId, GovernanceReceiver.Status.Cancelled
            )
        );
        receiver.execute(messageId, actions);
        vm.prank(guardian);
        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceReceiver.WrongStatus.selector, messageId, GovernanceReceiver.Status.Cancelled
            )
        );
        receiver.cancel(messageId);
        assertEq(target.hits(1), 0);
    }

    /// A failed decision is kept, and can be retried without a new vote.
    function test_aFailedDecisionCanBeRetried() public {
        Action[] memory actions = _hit(5);
        bytes32 messageId = _queue(actions);
        _wait();
        target.setFailing(true);
        vm.expectEmit(address(receiver));
        emit GovernanceReceiver.DecisionFailed(
            messageId,
            1,
            abi.encodeWithSelector(
                GovernanceReceiver.ActionFailed.selector, 0, abi.encodeWithSelector(Target.Failing.selector, 5)
            )
        );
        assertFalse(receiver.execute(messageId, actions));
        assertEq(uint8(receiver.statusOf(messageId)), uint8(GovernanceReceiver.Status.Failed));
        // A failed decision is retried, not executed; a queued one is executed, not retried.
        vm.expectRevert(
            abi.encodeWithSelector(GovernanceReceiver.WrongStatus.selector, messageId, GovernanceReceiver.Status.Failed)
        );
        receiver.execute(messageId, actions);
        // Retrying while it still fails keeps it failed.
        assertFalse(receiver.retry(messageId, actions));
        target.setFailing(false);
        vm.prank(mallory);
        assertTrue(receiver.retry(messageId, actions));
        assertEq(target.hits(5), 1);
        assertEq(uint8(receiver.statusOf(messageId)), uint8(GovernanceReceiver.Status.Executed));
    }

    function test_retry_refusesAQueuedDecision() public {
        Action[] memory actions = _hit(1);
        bytes32 messageId = _queue(actions);
        _wait();
        vm.expectRevert(
            abi.encodeWithSelector(GovernanceReceiver.WrongStatus.selector, messageId, GovernanceReceiver.Status.Queued)
        );
        receiver.retry(messageId, actions);
    }

    /// When one action fails, none takes effect.
    function test_aDecisionRunsAllOrNothing() public {
        Action[] memory actions = new Action[](2);
        actions[0] = _hit(1)[0];
        actions[1] = Action({target: address(receiver), value: 0, data: abi.encodeCall(receiver.setDelay, (0))});
        bytes32 messageId = _queue(actions);
        _wait();
        assertFalse(receiver.execute(messageId, actions));
        assertEq(target.hits(1), 0, "the first action is undone");
    }

    /// A failed decision can be cancelled too.
    function test_aFailedDecisionCanBeCancelled() public {
        Action[] memory actions = _hit(1);
        bytes32 messageId = _queue(actions);
        _wait();
        target.setFailing(true);
        receiver.execute(messageId, actions);
        vm.prank(guardian);
        receiver.cancel(messageId);
        target.setFailing(false);
        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceReceiver.WrongStatus.selector, messageId, GovernanceReceiver.Status.Cancelled
            )
        );
        receiver.retry(messageId, actions);
    }

    /// An executed decision can't run again, by anyone, nor from inside itself.
    function test_anExecutedDecisionCantRunAgain() public {
        Action[] memory actions = _hit(9);
        bytes32 messageId = _queue(actions);
        _wait();
        receiver.execute(messageId, actions);
        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceReceiver.WrongStatus.selector, messageId, GovernanceReceiver.Status.Executed
            )
        );
        receiver.execute(messageId, actions);
        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceReceiver.WrongStatus.selector, messageId, GovernanceReceiver.Status.Executed
            )
        );
        receiver.retry(messageId, actions);
        vm.prank(guardian);
        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceReceiver.WrongStatus.selector, messageId, GovernanceReceiver.Status.Executed
            )
        );
        receiver.cancel(messageId);
        assertEq(target.hits(9), 1);
    }

    function test_aDecisionCantReenterTheReceiver() public {
        Reenterer reenterer = new Reenterer();
        // The decision's action calls back into execute: it's refused, so the decision fails.
        Action[] memory actions = new Action[](1);
        actions[0] = Action({
            target: address(reenterer),
            value: 0,
            data: abi.encodeCall(
                Reenterer.call, (address(receiver), abi.encodeCall(receiver.execute, (bytes32(0), new Action[](0))))
            )
        });
        bytes32 messageId = _queue(actions);
        _wait();
        vm.expectEmit(address(receiver));
        emit GovernanceReceiver.DecisionFailed(
            messageId,
            1,
            abi.encodeWithSelector(
                GovernanceReceiver.ActionFailed.selector,
                0,
                abi.encodeWithSelector(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector)
            )
        );
        assertFalse(receiver.execute(messageId, actions));
    }

    /// An expired decision never runs: one that arrives too late, one left queued, and one left
    /// failed.
    function test_aDecisionThatArrivesExpiredNeverRuns() public {
        Action[] memory actions = _hit(1);
        uint256 id = _pass(actions);
        bytes32 messageId = _send(id);
        vm.warp(sender.proposalOf(id).expiresAt);
        vm.expectEmit(address(receiver));
        emit GovernanceReceiver.DecisionExpired(messageId, id);
        assertTrue(remoteRouter.execute(messageId), "it's taken, so CCIP doesn't retry it");
        assertEq(uint8(receiver.statusOf(messageId)), uint8(GovernanceReceiver.Status.Expired));
        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceReceiver.WrongStatus.selector, messageId, GovernanceReceiver.Status.Expired
            )
        );
        receiver.execute(messageId, actions);
        vm.prank(guardian);
        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceReceiver.WrongStatus.selector, messageId, GovernanceReceiver.Status.Expired
            )
        );
        receiver.cancel(messageId);
    }

    function test_aQueuedDecisionExpires() public {
        Action[] memory actions = _hit(1);
        bytes32 messageId = _queue(actions);
        vm.warp(receiver.decisionOf(messageId).expiresAt);
        assertEq(uint8(receiver.statusOf(messageId)), uint8(GovernanceReceiver.Status.Expired));
        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceReceiver.WrongStatus.selector, messageId, GovernanceReceiver.Status.Expired
            )
        );
        receiver.execute(messageId, actions);
        assertEq(target.hits(1), 0);
        // Nor can it be cancelled once it's expired.
        vm.prank(guardian);
        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceReceiver.WrongStatus.selector, messageId, GovernanceReceiver.Status.Expired
            )
        );
        receiver.cancel(messageId);
    }

    function test_aDecisionTooLateToWaitOutItsDelayIsExpired() public {
        Action[] memory actions = _hit(1);
        uint256 id = _pass(actions);
        bytes32 messageId = _send(id);
        // Arriving its delay or less before it expires, it could never run.
        vm.warp(sender.proposalOf(id).expiresAt - DELAY);
        vm.expectEmit(address(receiver));
        emit GovernanceReceiver.DecisionExpired(messageId, id);
        assertTrue(remoteRouter.execute(messageId));
        assertEq(uint8(receiver.statusOf(messageId)), uint8(GovernanceReceiver.Status.Expired));
    }

    function test_aDecisionRunsInTheLastSecondOfItsWindow() public {
        Action[] memory actions = _hit(1);
        uint256 id = _pass(actions);
        bytes32 messageId = _send(id);
        uint64 expiresAt = sender.proposalOf(id).expiresAt;
        // A second earlier, it's queued, with one second to run in.
        vm.warp(expiresAt - DELAY - 1);
        assertTrue(remoteRouter.execute(messageId));
        assertEq(receiver.decisionOf(messageId).eta, expiresAt - 1);
        vm.warp(expiresAt - 2);
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.TooEarly.selector, messageId, expiresAt - 1));
        receiver.execute(messageId, actions);
        vm.warp(expiresAt - 1);
        assertTrue(receiver.execute(messageId, actions));
        assertEq(target.hits(1), 1);
    }

    function test_aFailedDecisionExpires() public {
        Action[] memory actions = _hit(1);
        bytes32 messageId = _queue(actions);
        _wait();
        target.setFailing(true);
        receiver.execute(messageId, actions);
        target.setFailing(false);
        vm.warp(receiver.decisionOf(messageId).expiresAt);
        vm.expectRevert(
            abi.encodeWithSelector(
                GovernanceReceiver.WrongStatus.selector, messageId, GovernanceReceiver.Status.Expired
            )
        );
        receiver.retry(messageId, actions);
        assertEq(target.hits(1), 0);
    }

    // ---------------------------------------------------------------------------------------------
    // Checked on arrival, and on execution
    // ---------------------------------------------------------------------------------------------

    function test_onlyTheActionsVotedOnRun() public {
        bytes32 messageId = _queue(_hit(1));
        _wait();
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.WrongActions.selector, messageId));
        receiver.execute(messageId, _hit(2));
    }

    function test_aMessageArrivesOnce() public {
        Action[] memory actions = _hit(1);
        bytes32 messageId = _queue(actions);
        Client.Any2EVMMessage memory m = remoteRouter.messageOf(messageId);
        vm.prank(address(remoteRouter));
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.AlreadyReceived.selector, messageId));
        receiver.ccipReceive(m);
        // The same proposal, in another message, is refused too.
        m.messageId = keccak256("again");
        vm.prank(address(remoteRouter));
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.DuplicateProposal.selector, 1, messageId));
        receiver.ccipReceive(m);
        // And CCIP won't run a message that succeeded again.
        vm.expectRevert();
        remoteRouter.execute(messageId);
    }

    function test_aMessageWithTokensOrBadActionsIsRefused() public {
        bytes memory from = abi.encode(address(sender));
        uint64 expiresAt = uint64(block.timestamp + 1 days);
        Client.Any2EVMMessage memory m = _forged(keccak256("tokens"), HOME, from, 1, _hit(1));
        m.destTokenAmounts = new Client.EVMTokenAmount[](1);
        vm.startPrank(address(remoteRouter));
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.BadMessage.selector, m.messageId));
        receiver.ccipReceive(m);
        m = _forged(keccak256("none"), HOME, from, 1, new Action[](0));
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.BadMessage.selector, m.messageId));
        receiver.ccipReceive(m);
        Action[] memory many = new Action[](MAX_ACTIONS + 1);
        m.data = abi.encode(uint256(1), expiresAt, abi.encode(many));
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.BadMessage.selector, m.messageId));
        receiver.ccipReceive(m);
        vm.stopPrank();
    }

    /// The largest decision a proposal may hold fits in the gas the sender gives the receiver.
    function test_theLargestDecisionFitsTheGasLimit() public {
        Action[] memory actions = new Action[](MAX_ACTIONS);
        // Eight actions of this size come within a few bytes of the payload's limit.
        uint256 size = (MAX_PAYLOAD - 32 * 2 - MAX_ACTIONS * (32 + 32 * 4)) / MAX_ACTIONS;
        size -= size % 32;
        for (uint256 i; i < MAX_ACTIONS; ++i) {
            actions[i] = Action({target: address(target), value: 0, data: new bytes(size)});
        }
        assertLe(abi.encode(actions).length, MAX_PAYLOAD);
        assertGt(abi.encode(actions).length, MAX_PAYLOAD - 300);
        bytes32 messageId = _send(_pass(actions));
        // Taking it costs under 70% of the gas the message carries, leaving a margin for changes.
        Client.Any2EVMMessage memory message = remoteRouter.messageOf(messageId);
        uint256 snapshot = vm.snapshotState();
        vm.prank(address(remoteRouter));
        uint256 before = gasleft();
        receiver.ccipReceive(message);
        uint256 used = before - gasleft();
        emit log_named_uint("gas to take the largest decision", used);
        assertLt(used, sender.RECEIVE_GAS() * 7 / 10);
        vm.revertToState(snapshot);
        // The mock router gives the receiver exactly the gas the message names, as CCIP does.
        assertEq(remoteRouter.gasLimitOf(_extraArgs()), sender.RECEIVE_GAS());
        assertTrue(remoteRouter.execute(messageId), "it fits");
        assertEq(uint8(receiver.statusOf(messageId)), uint8(GovernanceReceiver.Status.Queued));
    }

    // ---------------------------------------------------------------------------------------------
    // The receiver governs itself
    // ---------------------------------------------------------------------------------------------

    function test_theDelayAndGuardianChangeOnlyThroughADecision() public {
        vm.startPrank(mallory);
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.OnlySelf.selector, mallory));
        receiver.setDelay(1 days);
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.OnlySelf.selector, mallory));
        receiver.setGuardian(mallory);
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.OnlySelf.selector, mallory));
        receiver.runActions(_hit(1));
        vm.stopPrank();

        Action[] memory actions = new Action[](2);
        actions[0] = _self(abi.encodeCall(receiver.setDelay, (1 days)))[0];
        actions[1] = _self(abi.encodeCall(receiver.setGuardian, (carol)))[0];
        bytes32 messageId = _queue(actions);
        _wait();
        vm.expectEmit(address(receiver));
        emit GovernanceReceiver.DelaySet(1 days);
        vm.expectEmit(address(receiver));
        emit GovernanceReceiver.GuardianSet(carol);
        assertTrue(receiver.execute(messageId, actions));
        assertEq(receiver.delay(), 1 days);
        assertEq(receiver.guardian(), carol);
    }

    function test_aDecisionCanCancelAnother() public {
        Action[] memory first = _hit(1);
        bytes32 firstId = _queue(first);
        Action[] memory second = _self(abi.encodeCall(receiver.cancel, (firstId)));
        bytes32 secondId = _queue(second);
        _wait();
        assertTrue(receiver.execute(secondId, second));
        assertEq(uint8(receiver.statusOf(firstId)), uint8(GovernanceReceiver.Status.Cancelled));
    }

    function test_actionsCanSendEther() public {
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(receiver).call{value: 1 ether}("");
        assertTrue(ok);
        Action[] memory actions = new Action[](1);
        actions[0] = Action({target: address(target), value: 0.4 ether, data: abi.encodeCall(Target.hit, (3))});
        bytes32 messageId = _queue(actions);
        _wait();
        assertTrue(receiver.execute(messageId, actions));
        assertEq(target.paid(3), 0.4 ether);
        assertEq(address(receiver).balance, 0.6 ether);
    }

    // ---------------------------------------------------------------------------------------------
    // Fuzzing
    // ---------------------------------------------------------------------------------------------

    /// A decision runs exactly when its delay has passed and it hasn't expired.
    function testFuzz_runsOnlyBetweenItsDelayAndItsExpiry(uint32 later) public {
        Action[] memory actions = _hit(1);
        bytes32 messageId = _queue(actions);
        GovernanceReceiver.Decision memory d = receiver.decisionOf(messageId);
        vm.warp(block.timestamp + later);
        bool runnable = block.timestamp >= d.eta && block.timestamp < d.expiresAt;
        if (runnable) {
            assertTrue(receiver.execute(messageId, actions));
            assertEq(target.hits(1), 1);
        } else {
            vm.expectRevert();
            receiver.execute(messageId, actions);
        }
    }

    /// No caller but the router, and no sender but the governance's, gets a decision in.
    function testFuzz_strangersAreRefused(address caller, uint64 chain, address from) public {
        vm.assume(caller != address(remoteRouter));
        Client.Any2EVMMessage memory m = _forged(keccak256("f"), chain, abi.encode(from), 1, _hit(1));
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.InvalidRouter.selector, caller));
        receiver.ccipReceive(m);
        vm.assume(chain != HOME || from != address(sender));
        vm.prank(address(remoteRouter));
        vm.expectRevert(abi.encodeWithSelector(GovernanceReceiver.UnknownSender.selector, chain, m.sender));
        receiver.ccipReceive(m);
    }

    // ---------------------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------------------

    function _forged(bytes32 messageId, uint64 chain, bytes memory from, uint256 proposalId, Action[] memory actions)
        internal
        view
        returns (Client.Any2EVMMessage memory)
    {
        return Client.Any2EVMMessage({
            messageId: messageId,
            sourceChainSelector: chain,
            sender: from,
            data: abi.encode(proposalId, uint64(block.timestamp + 10 days), abi.encode(actions)),
            destTokenAmounts: new Client.EVMTokenAmount[](0)
        });
    }

    function _extraArgs() internal view returns (bytes memory) {
        return Client._argsToBytes(
            Client.GenericExtraArgsV2({gasLimit: sender.RECEIVE_GAS(), allowOutOfOrderExecution: true})
        );
    }
}
