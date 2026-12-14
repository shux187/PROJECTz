// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Action, MAX_ACTIONS, MAX_PAYLOAD} from "../src/Action.sol";
import {GovernanceReceiver} from "../src/GovernanceReceiver.sol";
import {GovernanceSender} from "../src/GovernanceSender.sol";
import {IRouterClient} from "../src/vendor/ccip/interfaces/IRouterClient.sol";
import {Base} from "./Base.t.sol";
import {EtherRefuser} from "./mocks/Target.sol";

contract GovernanceSenderTest is Base {
    function _voters(address a, address b, address c) internal pure returns (address[] memory voters) {
        voters = new address[](3);
        (voters[0], voters[1], voters[2]) = (a, b, c);
    }

    function test_constructor_refusesBadSettings() public {
        address[] memory voters = _voters(alice, bob, carol);
        vm.expectRevert(GovernanceSender.ZeroAddress.selector);
        new GovernanceSender(IRouterClient(address(0)), voters, 2, VOTING, VALIDITY, owner);
        vm.expectRevert(abi.encodeWithSelector(GovernanceSender.NotAContract.selector, alice));
        new GovernanceSender(IRouterClient(alice), voters, 2, VOTING, VALIDITY, owner);
        // A quorum of half or less, or more than there are voters.
        vm.expectRevert(GovernanceSender.BadConfig.selector);
        new GovernanceSender(homeRouter, voters, 1, VOTING, VALIDITY, owner);
        vm.expectRevert(GovernanceSender.BadConfig.selector);
        new GovernanceSender(homeRouter, voters, 4, VOTING, VALIDITY, owner);
        vm.expectRevert(GovernanceSender.BadConfig.selector);
        new GovernanceSender(homeRouter, voters, 2, 0, VALIDITY, owner);
        vm.expectRevert(GovernanceSender.BadConfig.selector);
        new GovernanceSender(homeRouter, voters, 2, VOTING, 0, owner);
        // Periods over a year, which could overflow a proposal's times; a year each is taken.
        vm.expectRevert(GovernanceSender.BadConfig.selector);
        new GovernanceSender(homeRouter, voters, 2, 365 days + 1, VALIDITY, owner);
        vm.expectRevert(GovernanceSender.BadConfig.selector);
        new GovernanceSender(homeRouter, voters, 2, VOTING, 365 days + 1, owner);
        new GovernanceSender(homeRouter, voters, 2, 365 days, 365 days, owner);
        vm.expectRevert(GovernanceSender.ZeroAddress.selector);
        new GovernanceSender(homeRouter, _voters(alice, address(0), carol), 2, VOTING, VALIDITY, owner);
        vm.expectRevert(GovernanceSender.BadConfig.selector);
        new GovernanceSender(homeRouter, _voters(alice, bob, alice), 2, VOTING, VALIDITY, owner);
        vm.expectRevert(GovernanceSender.BadConfig.selector);
        new GovernanceSender(homeRouter, new address[](0), 0, VOTING, VALIDITY, owner);
    }

    function test_constructor_setsItUp() public view {
        assertEq(address(sender.router()), address(homeRouter));
        assertEq(sender.quorum(), 2);
        assertEq(sender.voterCount(), 3);
        assertEq(sender.votingPeriod(), VOTING);
        assertEq(sender.validity(), VALIDITY);
        assertTrue(sender.isVoter(alice) && sender.isVoter(bob) && sender.isVoter(carol));
        assertFalse(sender.isVoter(mallory));
        assertEq(sender.owner(), owner);
        assertEq(sender.receiverOf(REMOTE), address(receiver));
    }

    function test_setReceiver_onlyByTheOwner() public {
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, mallory));
        sender.setReceiver(REMOTE, mallory);
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(GovernanceSender.UnknownChain.selector, uint64(0)));
        sender.setReceiver(0, mallory);
        vm.prank(owner);
        vm.expectEmit(address(sender));
        emit GovernanceSender.ReceiverSet(REMOTE, address(0));
        sender.setReceiver(REMOTE, address(0));
        assertEq(sender.receiverOf(REMOTE), address(0));
    }

    function test_propose_encodesTheActionsOnce() public {
        Action[] memory actions = _hit(7);
        vm.prank(alice);
        vm.expectEmit(address(sender));
        emit GovernanceSender.ProposalCreated(
            1,
            REMOTE,
            alice,
            address(receiver),
            uint64(block.timestamp) + VOTING,
            uint64(block.timestamp) + VOTING + VALIDITY,
            abi.encode(actions)
        );
        uint256 id = sender.propose(REMOTE, actions);
        assertEq(id, 1);
        assertEq(sender.proposalCount(), 1);
        GovernanceSender.Proposal memory p = sender.proposalOf(id);
        assertEq(p.chain, REMOTE);
        assertEq(p.receiver, address(receiver));
        assertEq(p.payload, abi.encode(actions));
        assertEq(p.approvals, 0);
        assertFalse(p.sent);
        assertEq(uint8(sender.stateOf(id)), uint8(GovernanceSender.State.Voting));
    }

    function test_propose_refusesBadProposals() public {
        Action[] memory actions = _hit(1);
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(GovernanceSender.NotVoter.selector, mallory));
        sender.propose(REMOTE, actions);
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(GovernanceSender.UnknownChain.selector, HOME));
        sender.propose(HOME, actions);
        vm.expectRevert(GovernanceSender.BadActions.selector);
        sender.propose(REMOTE, new Action[](0));
        vm.expectRevert(GovernanceSender.BadActions.selector);
        sender.propose(REMOTE, new Action[](MAX_ACTIONS + 1));
        actions[0].target = address(0);
        vm.expectRevert(GovernanceSender.BadActions.selector);
        sender.propose(REMOTE, actions);
        actions[0] = Action({target: address(target), value: 0, data: new bytes(MAX_PAYLOAD)});
        vm.expectRevert(GovernanceSender.BadActions.selector);
        sender.propose(REMOTE, actions);
        vm.stopPrank();
    }

    function test_approve_onceByEachVoter_whileVotingIsOpen() public {
        vm.prank(alice);
        uint256 id = sender.propose(REMOTE, _hit(1));
        vm.prank(mallory);
        vm.expectRevert(abi.encodeWithSelector(GovernanceSender.NotVoter.selector, mallory));
        sender.approve(id);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(GovernanceSender.UnknownProposal.selector, 2));
        sender.approve(2);
        vm.prank(alice);
        vm.expectEmit(address(sender));
        emit GovernanceSender.Approved(id, alice, 1);
        sender.approve(id);
        assertTrue(sender.hasApproved(id, alice));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(GovernanceSender.AlreadyApproved.selector, id, alice));
        sender.approve(id);
        vm.warp(block.timestamp + VOTING);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(GovernanceSender.VotingClosed.selector, id));
        sender.approve(id);
        assertEq(uint8(sender.stateOf(id)), uint8(GovernanceSender.State.Defeated));
    }

    function test_states_followTheVoteAndTheClock() public {
        assertEq(uint8(sender.stateOf(1)), uint8(GovernanceSender.State.Unknown));
        uint256 id = _pass(_hit(1));
        // Passed as soon as the quorum approves, while voting's still open, and until it expires.
        assertEq(uint8(sender.stateOf(id)), uint8(GovernanceSender.State.Passed));
        vm.warp(block.timestamp + VOTING + VALIDITY - 1);
        assertEq(uint8(sender.stateOf(id)), uint8(GovernanceSender.State.Passed));
        vm.warp(block.timestamp + 1);
        assertEq(uint8(sender.stateOf(id)), uint8(GovernanceSender.State.Expired));
        vm.expectRevert(
            abi.encodeWithSelector(GovernanceSender.NotSendable.selector, id, GovernanceSender.State.Expired)
        );
        sender.sendDecision{value: FEE}(id);
    }

    function test_sendDecision_onlyOnceItsPassed() public {
        vm.prank(alice);
        uint256 id = sender.propose(REMOTE, _hit(1));
        vm.prank(alice);
        sender.approve(id);
        vm.expectRevert(
            abi.encodeWithSelector(GovernanceSender.NotSendable.selector, id, GovernanceSender.State.Voting)
        );
        sender.sendDecision{value: FEE}(id);
        vm.expectRevert(
            abi.encodeWithSelector(GovernanceSender.NotSendable.selector, 9, GovernanceSender.State.Unknown)
        );
        sender.sendDecision{value: FEE}(9);
        vm.prank(bob);
        sender.approve(id);
        bytes32 messageId = _send(id);
        assertEq(uint8(sender.stateOf(id)), uint8(GovernanceSender.State.Sent));
        assertTrue(sender.proposalOf(id).sent);
        assertEq(remoteRouter.arrivalCount(), 1);
        assertEq(remoteRouter.arrivals(0), messageId);
        vm.expectRevert(abi.encodeWithSelector(GovernanceSender.NotSendable.selector, id, GovernanceSender.State.Sent));
        sender.sendDecision{value: FEE}(id);
    }

    function test_sendDecision_carriesTheEncodedActions() public {
        Action[] memory actions = _hit(3);
        uint256 id = _pass(actions);
        bytes32 messageId = _send(id);
        GovernanceSender.Proposal memory p = sender.proposalOf(id);
        assertEq(
            remoteRouter.messageOf(messageId).data, abi.encode(id, p.expiresAt, abi.encode(actions)), "the voted bytes"
        );
        assertEq(abi.decode(remoteRouter.messageOf(messageId).sender, (address)), address(sender));
        assertEq(remoteRouter.messageOf(messageId).sourceChainSelector, HOME);
    }

    function test_sendDecision_refundsWhatsOverTheFee() public {
        uint256 id = _pass(_hit(1));
        assertEq(sender.quote(id), FEE);
        uint256 before = bob.balance;
        vm.prank(bob);
        vm.expectEmit(false, true, false, true, address(sender));
        emit GovernanceSender.DecisionSent(bytes32(0), id, REMOTE, FEE);
        sender.sendDecision{value: 1 ether}(id);
        assertEq(bob.balance, before - FEE);
        assertEq(address(sender).balance, 0);
    }

    function test_sendDecision_refusesTooLittleFee_andARefusedRefund() public {
        uint256 id = _pass(_hit(1));
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(GovernanceSender.InsufficientFee.selector, FEE, FEE - 1));
        sender.sendDecision{value: FEE - 1}(id);
        EtherRefuser refuser = new EtherRefuser();
        vm.expectRevert(abi.encodeWithSelector(GovernanceSender.RefundFailed.selector, address(refuser), 1));
        refuser.send{value: FEE + 1}(address(sender), id);
        // Paying the fee exactly, it needs no refund.
        bytes32 messageId = refuser.send{value: FEE}(address(sender), id);
        assertTrue(messageId != bytes32(0));
    }

    function test_quote_refusesAnUnknownProposal() public {
        vm.expectRevert(abi.encodeWithSelector(GovernanceSender.UnknownProposal.selector, 1));
        sender.quote(1);
    }

    function test_aProposalKeepsItsReceiver_whenTheOwnerChangesIt() public {
        uint256 id = _pass(_hit(1));
        vm.prank(owner);
        sender.setReceiver(REMOTE, mallory);
        bytes32 messageId = _send(id);
        assertTrue(remoteRouter.execute(messageId));
        assertEq(uint8(receiver.statusOf(messageId)), uint8(GovernanceReceiver.Status.Queued));
    }

    function testFuzz_passesOnlyWithAQuorum(uint8 approvers, uint32 later) public {
        approvers = uint8(bound(approvers, 0, 3));
        vm.prank(alice);
        uint256 id = sender.propose(REMOTE, _hit(1));
        address[3] memory voters = [alice, bob, carol];
        for (uint256 i; i < approvers; ++i) {
            vm.prank(voters[i]);
            sender.approve(id);
        }
        vm.warp(block.timestamp + later);
        GovernanceSender.State state = sender.stateOf(id);
        if (approvers >= 2) {
            bool fresh = later < VOTING + VALIDITY;
            assertEq(uint8(state), uint8(fresh ? GovernanceSender.State.Passed : GovernanceSender.State.Expired));
        } else {
            bool open = later < VOTING;
            assertEq(uint8(state), uint8(open ? GovernanceSender.State.Voting : GovernanceSender.State.Defeated));
            vm.expectRevert(abi.encodeWithSelector(GovernanceSender.NotSendable.selector, id, state));
            sender.sendDecision{value: FEE}(id);
        }
    }
}
