// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Script, console} from "forge-std/Script.sol";
import {Action} from "../src/Action.sol";
import {GovernanceReceiver} from "../src/GovernanceReceiver.sol";
import {GovernanceSender} from "../src/GovernanceSender.sol";
import {IRouterClient} from "../src/vendor/ccip/interfaces/IRouterClient.sol";
import {Client} from "../src/vendor/ccip/libraries/Client.sol";
import {MockRouter} from "../test/mocks/MockRouter.sol";
import {Settings} from "../test/mocks/Settings.sol";

/// @notice The parts of CCIP's Router 1.2.0 the fork demo uses, beyond the client interface.
interface ICCIPRouter is IRouterClient {
    struct OffRamp {
        uint64 sourceChainSelector;
        address offRamp;
    }

    function typeAndVersion() external view returns (string memory);
    function getOnRamp(uint64 destChainSelector) external view returns (address);
    function getOffRamps() external view returns (OffRamp[] memory);
    function routeMessage(
        Client.Any2EVMMessage calldata message,
        uint16 gasForCallExactCheck,
        uint256 gasLimit,
        address receiver
    ) external returns (bool success, bytes memory retBytes, uint256 gasUsed);
}

interface ITypeAndVersion {
    function typeAndVersion() external view returns (string memory);
}

/// @title Demo
/// @notice Shows the messenger working, without broadcasting anything.
///   forge script script/Demo.s.sol                    on a local chain, with mock CCIP routers
///   forge script script/Demo.s.sol --sig "forks()"    on forks of Sepolia and Base Sepolia, with
///                                                     CCIP's real routers
/// The fork demo reads SEPOLIA_RPC_URL and BASE_SEPOLIA_RPC_URL, and uses public endpoints if
/// they're unset. It spends nothing: forks are local copies of the test networks.
contract Demo is Script {
    uint64 internal constant SEPOLIA = 16_015_286_601_757_825_753;
    uint64 internal constant BASE_SEPOLIA = 10_344_971_235_874_465_080;
    address internal constant SEPOLIA_ROUTER = 0x0BF3dE8c5D3e8A2B34D2BEeB17ABfCeBaf363A59;
    address internal constant BASE_SEPOLIA_ROUTER = 0xD3b06cEbF099CE7DA4AcCf578aaebFDBd6e88a93;
    uint256 internal constant FEE = 0.001 ether;
    uint64 internal constant VOTING = 3 days;
    uint64 internal constant VALIDITY = 7 days;
    uint64 internal constant DELAY = 2 days;
    bytes32 internal constant SALT = keccak256("p117-chainlink-governance-messenger");

    address internal immutable alice = makeAddr("alice");
    address internal immutable bob = makeAddr("bob");
    address internal immutable carol = makeAddr("carol");
    address internal immutable owner = makeAddr("owner");
    address internal immutable guardian = makeAddr("guardian");
    address internal immutable mallory = makeAddr("mallory");

    MockRouter internal homeRouter;
    MockRouter internal remoteRouter;
    GovernanceSender internal sender;
    GovernanceReceiver internal receiver;
    Settings internal settings;
    bytes32 internal firstDecision;
    Action[] internal firstActions;

    // ---------------------------------------------------------------------------------------------
    // On a local chain
    // ---------------------------------------------------------------------------------------------

    function run() external {
        _setUp();
        _aVoteCarriedOut();
        _aFailedDecisionRetried();
        _aDecisionCancelled();
        _aStrangersDecision();
        _aReplay();
        _expiry();
    }

    function _setUp() internal {
        homeRouter = new MockRouter(SEPOLIA, FEE);
        remoteRouter = new MockRouter(BASE_SEPOLIA, FEE);
        homeRouter.setRemote(BASE_SEPOLIA, remoteRouter);
        remoteRouter.setRemote(SEPOLIA, homeRouter);
        sender = new GovernanceSender(homeRouter, _voters(), 2, VOTING, VALIDITY, owner);
        receiver = new GovernanceReceiver(address(remoteRouter), SEPOLIA, address(sender), DELAY, guardian);
        vm.prank(owner);
        sender.setReceiver(BASE_SEPOLIA, address(receiver));
        settings = new Settings(address(receiver));
        vm.deal(alice, 1 ether);
        vm.deal(bob, 1 ether);
        vm.deal(mallory, 1 ether);
        vm.deal(carol, 1 ether);
        console.log(
            "Votes are held on Sepolia by alice, bob and carol, two of whom must approve. Decisions are carried out on Base Sepolia by the receiver, which owns a Settings contract, after a delay of two days in which the guardian can cancel them."
        );
    }

    function _aVoteCarriedOut() internal {
        firstActions.push(_call(address(settings), 0, abi.encodeCall(Settings.setRate, (250))));
        uint256 id = _pass(firstActions);
        uint256 quoted = sender.quote(id);
        uint256 before = bob.balance;
        vm.prank(bob);
        firstDecision = sender.sendDecision{value: 0.01 ether}(id);
        require(bob.balance == before - quoted, "the overpaid fee is refunded");
        require(remoteRouter.execute(firstDecision), "CCIP delivers the decision");
        GovernanceReceiver.Decision memory d = receiver.decisionOf(firstDecision);
        console.log(
            string.concat(
                "Proposal 1, to set the rate to 250 on Base Sepolia, is approved by alice and bob. bob sends it, paying 0.01 ether for CCIP's fee of ",
                _ether(quoted),
                ": the rest is refunded. CCIP delivers it, and it's queued for two days."
            )
        );
        try receiver.execute(firstDecision, firstActions) {
            revert("it runs before its delay");
        } catch (bytes memory reason) {
            require(bytes4(reason) == GovernanceReceiver.TooEarly.selector, "TooEarly");
        }
        vm.warp(d.eta);
        vm.prank(mallory);
        require(receiver.execute(firstDecision, firstActions), "it runs");
        require(settings.rate() == 250, "the rate is 250");
        console.log(
            "Carried out at once, it's refused with TooEarly. Two days later anyone can carry it out: mallory does, and the rate on Base Sepolia is 250."
        );
    }

    function _aFailedDecisionRetried() internal {
        Action[] memory actions = new Action[](1);
        actions[0] = _call(bob, 0.5 ether, "");
        bytes32 id = _deliver(actions);
        vm.warp(block.timestamp + DELAY);
        require(!receiver.execute(id, actions), "it fails");
        require(receiver.statusOf(id) == GovernanceReceiver.Status.Failed, "it's kept as failed");
        vm.prank(carol);
        (bool ok,) = address(receiver).call{value: 0.5 ether}("");
        require(ok, "the treasury is funded");
        uint256 before = bob.balance;
        require(receiver.retry(id, actions), "the retry runs");
        require(bob.balance == before + 0.5 ether, "bob is paid");
        console.log(
            "Proposal 2 grants bob 0.5 ether from the receiver. When it's carried out, the receiver holds no ether, so the call fails: the decision is kept as Failed. Once carol funds the receiver, anyone retries it, with no new vote, and bob is paid."
        );
    }

    function _aDecisionCancelled() internal {
        Action[] memory actions = new Action[](1);
        actions[0] = _call(address(settings), 0, abi.encodeCall(Settings.setRate, (9999)));
        bytes32 id = _deliver(actions);
        vm.prank(guardian);
        receiver.cancel(id);
        vm.warp(block.timestamp + DELAY);
        try receiver.execute(id, actions) {
            revert("a cancelled decision runs");
        } catch (bytes memory reason) {
            require(bytes4(reason) == GovernanceReceiver.WrongStatus.selector, "WrongStatus");
        }
        require(settings.rate() == 250, "the rate is unchanged");
        console.log(
            "Proposal 3 would set the rate to 9999. It passes, but the guardian cancels it during its delay, and it's refused when carried out: the rate stays 250."
        );
    }

    function _aStrangersDecision() internal {
        address[] memory voters = new address[](1);
        voters[0] = mallory;
        GovernanceSender rogue = new GovernanceSender(homeRouter, voters, 1, VOTING, VALIDITY, mallory);
        Action[] memory actions = new Action[](1);
        actions[0] = _call(address(settings), 0, abi.encodeCall(Settings.setRate, (0)));
        vm.startPrank(mallory);
        rogue.setReceiver(BASE_SEPOLIA, address(receiver));
        uint256 id = rogue.propose(BASE_SEPOLIA, actions);
        rogue.approve(id);
        bytes32 messageId = rogue.sendDecision{value: FEE}(id);
        vm.stopPrank();
        require(!remoteRouter.execute(messageId), "the receiver refuses it");
        require(remoteRouter.stateOf(messageId) == MockRouter.State.FAILURE, "the message fails");
        try receiver.ccipReceive(remoteRouter.messageOf(messageId)) {
            revert("a stranger delivers a decision");
        } catch (bytes memory reason) {
            require(bytes4(reason) == GovernanceReceiver.InvalidRouter.selector, "InvalidRouter");
        }
        console.log(
            "mallory deploys a governance of her own on Sepolia, votes alone to set the rate to 0, and sends it to the receiver. CCIP delivers it, and the receiver refuses it with UnknownSender, so the message fails. Handed to the receiver straight, it's refused with InvalidRouter."
        );
    }

    function _aReplay() internal {
        try receiver.execute(firstDecision, firstActions) {
            revert("a decision runs twice");
        } catch (bytes memory reason) {
            require(bytes4(reason) == GovernanceReceiver.WrongStatus.selector, "WrongStatus");
        }
        Client.Any2EVMMessage memory again = remoteRouter.messageOf(firstDecision);
        vm.prank(address(remoteRouter));
        try receiver.ccipReceive(again) {
            revert("a decision arrives twice");
        } catch (bytes memory reason) {
            require(bytes4(reason) == GovernanceReceiver.AlreadyReceived.selector, "AlreadyReceived");
        }
        console.log(
            "Proposal 1 can't run again: carried out again it's refused with WrongStatus, and delivered again with AlreadyReceived."
        );
    }

    function _expiry() internal {
        Action[] memory actions = new Action[](1);
        actions[0] = _call(address(settings), 0, abi.encodeCall(Settings.setRate, (300)));
        uint256 late = _pass(actions);
        uint64 expiresAt = sender.proposalOf(late).expiresAt;
        vm.warp(expiresAt - 1 hours);
        vm.prank(bob);
        bytes32 id = sender.sendDecision{value: FEE}(late);
        vm.warp(expiresAt + 1 hours);
        require(remoteRouter.execute(id), "CCIP delivers it");
        require(receiver.statusOf(id) == GovernanceReceiver.Status.Expired, "it arrives expired");
        uint256 never = _pass(actions);
        vm.warp(sender.proposalOf(never).expiresAt);
        require(sender.stateOf(never) == GovernanceSender.State.Expired, "it expires unsent");
        require(settings.rate() == 250, "the rate is unchanged");
        console.log(
            "Proposal 4 is sent an hour before it expires, ten days after it was made, and CCIP delivers it two hours later: the receiver records it as Expired, and it never runs. Proposal 5 is never sent, and once it expires it can't be. The rate stays 250."
        );
    }

    // ---------------------------------------------------------------------------------------------
    // On forks of Sepolia and Base Sepolia, with CCIP's real routers
    // ---------------------------------------------------------------------------------------------

    function forks() external {
        // Sepolia: the votes, and the decision sent through CCIP's router.
        vm.createSelectFork(vm.envOr("SEPOLIA_RPC_URL", string("https://ethereum-sepolia-rpc.publicnode.com")));
        ICCIPRouter router = ICCIPRouter(SEPOLIA_ROUTER);
        address onRamp = router.getOnRamp(BASE_SEPOLIA);
        console.log(
            string.concat(
                "A fork of Sepolia at block ",
                vm.toString(block.number),
                ". CCIP's router there is ",
                router.typeAndVersion(),
                ", and its ramp for Base Sepolia is ",
                ITypeAndVersion(onRamp).typeAndVersion(),
                "."
            )
        );
        sender = new GovernanceSender(router, _voters(), 2, VOTING, VALIDITY, owner);
        address home = address(sender);
        // The receiver and the Settings it owns will be deployed on Base Sepolia with CREATE2, so
        // their addresses are known here, and the decision names them.
        bytes memory receiverCode = abi.encodePacked(
            type(GovernanceReceiver).creationCode, abi.encode(BASE_SEPOLIA_ROUTER, SEPOLIA, home, DELAY, guardian)
        );
        address receiverAt = vm.computeCreate2Address(SALT, keccak256(receiverCode));
        address settingsAt = vm.computeCreate2Address(
            SALT, keccak256(abi.encodePacked(type(Settings).creationCode, abi.encode(receiverAt)))
        );
        vm.prank(owner);
        sender.setReceiver(BASE_SEPOLIA, receiverAt);
        firstActions.push(_call(settingsAt, 0, abi.encodeCall(Settings.setRate, (250))));
        uint256 id = _pass(firstActions);
        uint256 fee = sender.quote(id);
        vm.deal(bob, 1 ether);
        vm.prank(bob);
        bytes32 messageId = sender.sendDecision{value: fee}(id);
        GovernanceSender.Proposal memory p = sender.proposalOf(id);
        uint256 gasLimit = sender.RECEIVE_GAS();
        // What CCIP carries: the data the sender sent, from the sender.
        Client.Any2EVMMessage memory message = Client.Any2EVMMessage({
            messageId: messageId,
            sourceChainSelector: SEPOLIA,
            sender: abi.encode(home),
            data: abi.encode(id, p.expiresAt, p.payload),
            destTokenAmounts: new Client.EVMTokenAmount[](0)
        });
        console.log(
            string.concat(
                "The governance votes on Sepolia: proposal 1, to set the rate to 250 on Base Sepolia, passes. CCIP's router quotes ",
                _ether(fee),
                " to carry it, and takes it as ",
                vm.toString(messageId),
                "."
            )
        );

        // Base Sepolia: CCIP's router delivers the decision, from its OffRamp for Sepolia.
        vm.createSelectFork(
            vm.envOr("BASE_SEPOLIA_RPC_URL", string("https://base-sepolia-rpc.publicnode.com"))
        );
        router = ICCIPRouter(BASE_SEPOLIA_ROUTER);
        address offRamp = _offRampFrom(router, SEPOLIA);
        receiver = GovernanceReceiver(payable(_create2(receiverCode)));
        settings = Settings(_create2(abi.encodePacked(type(Settings).creationCode, abi.encode(receiverAt))));
        require(address(receiver) == receiverAt && address(settings) == settingsAt, "deployed where the decision says");
        vm.prank(offRamp);
        (bool ok,,) = router.routeMessage(message, 5000, gasLimit, address(receiver));
        require(ok, "the router delivers the decision");
        require(receiver.statusOf(messageId) == GovernanceReceiver.Status.Queued, "it's queued");
        vm.warp(block.timestamp + DELAY);
        require(receiver.execute(messageId, firstActions), "it runs");
        require(settings.rate() == 250, "the rate is 250");
        console.log(
            string.concat(
                "A fork of Base Sepolia at block ",
                vm.toString(block.number),
                ". CCIP's router there is ",
                router.typeAndVersion(),
                ", and its ramp from Sepolia is ",
                ITypeAndVersion(offRamp).typeAndVersion(),
                ". From that ramp, the router delivers the decision to the receiver, which queues it; two days later it runs, and the rate is 250."
            )
        );

        message.messageId = keccak256("forged");
        vm.prank(mallory);
        try router.routeMessage(message, 5000, 300_000, address(receiver)) {
            revert("the router routes a stranger's message");
        } catch (bytes memory reason) {
            require(bytes4(reason) == bytes4(keccak256("OnlyOffRamp()")), "OnlyOffRamp");
        }
        vm.prank(mallory);
        try receiver.ccipReceive(message) {
            revert("the receiver takes a message from a stranger");
        } catch (bytes memory reason) {
            require(bytes4(reason) == GovernanceReceiver.InvalidRouter.selector, "InvalidRouter");
        }
        console.log(
            "mallory's copy of the decision is refused by CCIP's router with OnlyOffRamp, as only its ramps deliver messages, and handed to the receiver straight, by the receiver, with InvalidRouter."
        );
    }

    // ---------------------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------------------

    function _voters() internal view returns (address[] memory voters) {
        voters = new address[](3);
        (voters[0], voters[1], voters[2]) = (alice, bob, carol);
    }

    function _call(address target, uint256 value, bytes memory data) internal pure returns (Action memory) {
        return Action({target: target, value: value, data: data});
    }

    /// alice proposes the actions for Base Sepolia, and alice and bob approve them.
    function _pass(Action[] memory actions) internal returns (uint256 id) {
        vm.prank(alice);
        id = sender.propose(BASE_SEPOLIA, actions);
        vm.prank(alice);
        sender.approve(id);
        vm.prank(bob);
        sender.approve(id);
    }

    /// Passes the actions, sends the decision, and has CCIP deliver it.
    function _deliver(Action[] memory actions) internal returns (bytes32 id) {
        uint256 proposalId = _pass(actions);
        vm.prank(bob);
        id = sender.sendDecision{value: FEE}(proposalId);
        require(remoteRouter.execute(id), "CCIP delivers the decision");
    }

    /// Deploys code through the CREATE2 deployer every chain here has, at the address it predicts.
    function _create2(bytes memory code) internal returns (address deployed) {
        (bool ok, bytes memory ret) = CREATE2_FACTORY.call(abi.encodePacked(SALT, code));
        require(ok && ret.length == 20, "CREATE2 deployment");
        deployed = address(bytes20(ret));
    }

    /// The router's OffRamp for messages from a chain.
    function _offRampFrom(ICCIPRouter router, uint64 chain) internal view returns (address) {
        ICCIPRouter.OffRamp[] memory ramps = router.getOffRamps();
        for (uint256 i = ramps.length; i > 0; --i) {
            if (ramps[i - 1].sourceChainSelector == chain) return ramps[i - 1].offRamp;
        }
        revert("no OffRamp from that chain");
    }

    function _ether(uint256 amount) internal pure returns (string memory) {
        uint256 micros = amount / 1e12;
        string memory decimals = vm.toString(micros % 1e6);
        while (bytes(decimals).length < 6) {
            decimals = string.concat("0", decimals);
        }
        return string.concat(vm.toString(micros / 1e6), ".", decimals, " ether");
    }
}
