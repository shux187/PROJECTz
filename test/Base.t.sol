// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Test} from "forge-std/Test.sol";
import {Action} from "../src/Action.sol";
import {GovernanceReceiver} from "../src/GovernanceReceiver.sol";
import {GovernanceSender} from "../src/GovernanceSender.sol";
import {MockRouter} from "./mocks/MockRouter.sol";
import {Target} from "./mocks/Target.sol";

/// @notice Two chains joined by mock CCIP routers: the votes are held on home, by three voters of
/// whom two must approve, and decisions are carried out on remote, after a delay of two days.
abstract contract Base is Test {
    uint64 internal constant HOME = 16_015_286_601_757_825_753;
    uint64 internal constant REMOTE = 10_344_971_235_874_465_080;
    uint256 internal constant FEE = 0.001 ether;
    uint64 internal constant VOTING = 3 days;
    uint64 internal constant VALIDITY = 7 days;
    uint64 internal constant DELAY = 2 days;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");
    address internal owner = makeAddr("owner");
    address internal guardian = makeAddr("guardian");
    address internal mallory = makeAddr("mallory");

    MockRouter internal homeRouter;
    MockRouter internal remoteRouter;
    GovernanceSender internal sender;
    GovernanceReceiver internal receiver;
    Target internal target;

    function setUp() public virtual {
        vm.warp(1_700_000_000);
        homeRouter = new MockRouter(HOME, FEE);
        remoteRouter = new MockRouter(REMOTE, FEE);
        homeRouter.setRemote(REMOTE, remoteRouter);
        remoteRouter.setRemote(HOME, homeRouter);
        address[] memory voters = new address[](3);
        voters[0] = alice;
        voters[1] = bob;
        voters[2] = carol;
        sender = new GovernanceSender(homeRouter, voters, 2, VOTING, VALIDITY, owner);
        receiver = new GovernanceReceiver(address(remoteRouter), HOME, address(sender), DELAY, guardian);
        vm.prank(owner);
        sender.setReceiver(REMOTE, address(receiver));
        target = new Target();
        vm.deal(alice, 10 ether);
        vm.deal(bob, 10 ether);
        vm.deal(mallory, 10 ether);
    }

    /// @dev One action: hit the target with a tag.
    function _hit(uint256 tag) internal view returns (Action[] memory actions) {
        actions = new Action[](1);
        actions[0] = Action({target: address(target), value: 0, data: abi.encodeCall(Target.hit, (tag))});
    }

    /// @dev One action: the receiver calls itself with the data given.
    function _self(bytes memory data) internal view returns (Action[] memory actions) {
        actions = new Action[](1);
        actions[0] = Action({target: address(receiver), value: 0, data: data});
    }

    /// @dev alice proposes the actions, and alice and bob approve them.
    function _pass(Action[] memory actions) internal returns (uint256 proposalId) {
        vm.prank(alice);
        proposalId = sender.propose(REMOTE, actions);
        vm.prank(alice);
        sender.approve(proposalId);
        vm.prank(bob);
        sender.approve(proposalId);
    }

    /// @dev bob sends a proposal's decision, paying the fee.
    function _send(uint256 proposalId) internal returns (bytes32 messageId) {
        vm.prank(bob);
        messageId = sender.sendDecision{value: FEE}(proposalId);
    }

    /// @dev Passes, sends and delivers the actions; returns the message's ID.
    function _queue(Action[] memory actions) internal returns (bytes32 messageId) {
        messageId = _send(_pass(actions));
        assertTrue(remoteRouter.execute(messageId), "CCIP delivers the decision");
    }

    /// @dev Moves time on by the delay.
    function _wait() internal {
        vm.warp(block.timestamp + DELAY);
    }
}
