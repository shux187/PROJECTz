// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Script, console} from "forge-std/Script.sol";
import {AutoRefund} from "../src/AutoRefund.sol";
import {DeliveryTracker} from "../src/DeliveryTracker.sol";
import {MockForwarder} from "../test/mocks/MockForwarder.sol";
import {Reports} from "../test/utils/Reports.sol";

/// @notice The parts of Chainlink's forwarders the fork demo calls, as deployed on Sepolia: the
/// KeystoneForwarder that deployed workflows' reports go through, and the MockKeystoneForwarder
/// that CRE's simulations use.
interface IChainlinkForwarder {
    function typeAndVersion() external view returns (string memory);
    function report(address receiver, bytes calldata rawReport, bytes calldata context, bytes[] calldata signatures)
        external;
    function getTransmissionInfo(address receiver, bytes32 workflowExecutionId, bytes2 reportId)
        external
        view
        returns (MockForwarder.TransmissionInfo memory);
}

/// @notice Shows the escrow at work, printing each step and checking each outcome, so the demo
/// fails if anything isn't as it says. Nothing is broadcast: both runs are simulations on this
/// machine, and the fork's changes never leave it. The workflow's part is played by the script,
/// which reads what the workflow reads, and builds its report as CRE's DON builds it.
///   forge script script/Demo.s.sol
///       a local chain, with the mock forwarder in test/mocks;
///   forge script script/Demo.s.sol --sig "fork()" --fork-url <a Sepolia RPC>
///       a fork of Sepolia, with Chainlink's own forwarders.
contract Demo is Script {
    string internal constant NAME = "p115-auto-refund";
    address internal constant SEPOLIA_FORWARDER = 0xF8344CFd5c43616a4366C34E3EEE75af79a74482;
    address internal constant SEPOLIA_MOCK_FORWARDER = 0x15fC6ae953E024d975e77382eEeC56A9101f9F88;

    address internal immutable alice = makeAddr("alice");
    address internal immutable bob = makeAddr("bob");
    address internal immutable carrier = makeAddr("carrier");
    address internal immutable mallory = makeAddr("mallory");
    address internal immutable workflowOwner = makeAddr("workflow owner");

    uint256 internal executions;
    DeliveryTracker internal tracker;
    MockForwarder internal forwarder;
    AutoRefund internal escrow;
    /// @dev Each parcel's shipment reference, and its price, by payment number.
    bytes32[4] internal parcels;
    uint256[4] internal prices = [uint256(0), 0.05 ether, 0.03 ether, 0.02 ether];
    /// @dev The execution ID of the report that refunded parcel 1.
    bytes32 internal firstReport;

    /// @notice An escrow's life on a local chain: a refund the workflow makes by itself, which
    /// happens once; forged reports refused; a payment released on delivery; and a report that came
    /// too early, delivered again.
    function run() external {
        _payments();
        _aFailedDeliveryIsRefunded();
        _onlyOnce();
        _forgedReports();
        _aDelivery();
        _aReportTooEarly();
        require(address(escrow).balance == 0, "the escrow holds nothing");
        require(escrow.owed(alice) == 0 && escrow.owed(bob) == 0, "the escrow owes nothing");
        console.log("The escrow owes nothing, and holds nothing.");
    }

    function _payments() internal {
        tracker = new DeliveryTracker(carrier);
        forwarder = new MockForwarder();
        escrow = new AutoRefund(address(forwarder), tracker, workflowOwner, NAME);
        console.log(
            string.concat(
                "The escrow takes reports only through the forwarder, from workflow \"",
                NAME,
                "\" (encoded ",
                _hex10(escrow.workflowName()),
                ") of its owner ",
                vm.toString(workflowOwner),
                "."
            )
        );
        vm.deal(alice, 1 ether);
        for (uint256 i = 1; i <= 3; ++i) {
            vm.prank(alice);
            (uint256 id, bytes32 shipment) = escrow.pay{value: prices[i]}(bob);
            require(id == i, "payments are numbered from 1");
            parcels[i] = shipment;
        }
        console.log(
            string.concat(
                "alice pays bob ",
                _ether(prices[1]),
                ", ",
                _ether(prices[2]),
                " and ",
                _ether(prices[3]),
                " for three parcels: payments 1 to 3. Parcel 1's shipment reference, which bob gives the carrier, is ",
                vm.toString(parcels[1]),
                "."
            )
        );
    }

    function _aFailedDeliveryIsRefunded() internal {
        vm.prank(carrier);
        tracker.recordFailed(parcels[1], "address unknown");
        uint256 due = escrow.refundablePayment(parcels[1]);
        require(due == 1, "the workflow reads payment 1 as refundable");
        firstReport = _send(address(forwarder), address(escrow), escrow.workflowName(), 1, parcels[1]);
        require(_succeeded(address(escrow), firstReport), "the refund's report is taken");
        require(alice.balance == 1 ether - prices[2] - prices[3], "alice has parcel 1's price back");
        console.log(
            string.concat(
                "The carrier records parcel 1 as failed. The workflow, woken by the DeliveryFailed event, reads ",
                "refundablePayment, which names payment ",
                vm.toString(due),
                ", and sends its report through the forwarder: alice gets ",
                _ether(prices[1]),
                " back, and nobody else did anything."
            )
        );
    }

    function _onlyOnce() internal {
        bytes memory raw = Reports.raw(firstReport, escrow.workflowName(), workflowOwner, Reports.refund(1, parcels[1]));
        try forwarder.report(address(escrow), raw, "", new bytes[](0)) {
            revert("the forwarder sends a report again");
        } catch (bytes memory reason) {
            require(bytes4(reason) == MockForwarder.AlreadyAttempted.selector, "AlreadyAttempted");
        }
        bytes32 again = _send(address(forwarder), address(escrow), escrow.workflowName(), 1, parcels[1]);
        require(!_succeeded(address(escrow), again), "another run's report is refused");
        console.log(
            string.concat(
                "The same report again is refused by the forwarder with AlreadyAttempted, and another run's report ",
                "by the escrow with ",
                _refusal(escrow.workflowName(), workflowOwner, 1, parcels[1]),
                ": the refund happens once."
            )
        );
    }

    function _forgedReports() internal {
        try escrow.onReport(Reports.metadata(escrow.workflowName(), workflowOwner), Reports.refund(2, parcels[2])) {
            revert("a report straight to the escrow is taken");
        } catch (bytes memory reason) {
            require(bytes4(reason) == AutoRefund.NotForwarder.selector, "NotForwarder");
        }
        bytes10 hers = escrow.encodeWorkflowName("mallory's workflow");
        bytes32 forged = _sendAs(address(forwarder), address(escrow), hers, mallory, 2, parcels[2]);
        require(!_succeeded(address(escrow), forged), "her workflow's report is refused");
        bytes32 posing = _send(address(forwarder), address(escrow), escrow.workflowName(), 2, parcels[2]);
        require(!_succeeded(address(escrow), posing), "a report for a parcel that hasn't failed is refused");
        console.log(
            string.concat(
                "mallory's forged refunds of payment 2, whose parcel hasn't failed, are refused: sent straight to the ",
                "escrow, with NotForwarder; from her own workflow, with ",
                _refusal(hers, mallory, 2, parcels[2]),
                "; and even in the workflow's own name, which on a real chain only Chainlink's DON can sign for, with ",
                _refusal(escrow.workflowName(), workflowOwner, 2, parcels[2]),
                ", as the carrier hasn't recorded a failure."
            )
        );
    }

    function _aDelivery() internal {
        vm.prank(carrier);
        tracker.recordDelivered(parcels[2]);
        vm.prank(bob);
        escrow.claimPayment(2);
        require(bob.balance == prices[2], "bob is paid for parcel 2");
        console.log(
            string.concat("The carrier records parcel 2 as delivered, and bob claims its ", _ether(prices[2]), ".")
        );
    }

    function _aReportTooEarly() internal {
        bytes32 early = _send(address(forwarder), address(escrow), escrow.workflowName(), 3, parcels[3]);
        require(
            forwarder.getTransmissionInfo(address(escrow), early, Reports.REPORT_ID).state
                == MockForwarder.TransmissionState.FAILED,
            "an early report fails"
        );
        vm.prank(carrier);
        tracker.recordFailed(parcels[3], "damaged");
        bytes memory raw = Reports.raw(early, escrow.workflowName(), workflowOwner, Reports.refund(3, parcels[3]));
        forwarder.report(address(escrow), raw, "", new bytes[](0));
        require(_succeeded(address(escrow), early), "the same report, sent again, is taken");
        require(alice.balance == 1 ether - prices[2], "alice has parcel 3's price back");
        console.log(
            string.concat(
                "A report for parcel 3 that arrives before the carrier's record fails, and the forwarder marks it ",
                "failed, not sent. Once the carrier records parcel 3 as failed, the same report is sent again, and ",
                "alice gets ",
                _ether(prices[3]),
                " back."
            )
        );
    }

    /// @notice On a fork of Sepolia: Chainlink's MockKeystoneForwarder, which CRE's simulations
    /// use, routes the workflow's report to an escrow made for it, and refunds the payer; and
    /// Chainlink's KeystoneForwarder refuses the same report, which the DON hasn't signed.
    function fork() external {
        require(block.chainid == 11_155_111, "run with --fork-url and a Sepolia RPC");
        console.log(
            string.concat(
                "A fork of Sepolia at block ",
                vm.toString(block.number),
                ". At ",
                vm.toString(SEPOLIA_FORWARDER),
                " is ",
                IChainlinkForwarder(SEPOLIA_FORWARDER).typeAndVersion(),
                ", and at ",
                vm.toString(SEPOLIA_MOCK_FORWARDER),
                " ",
                IChainlinkForwarder(SEPOLIA_MOCK_FORWARDER).typeAndVersion(),
                "."
            )
        );
        tracker = new DeliveryTracker(carrier);
        vm.deal(alice, 1 ether);
        _throughTheMockForwarder();
        _theProductionForwarderNeedsTheDON();
    }

    function _throughTheMockForwarder() internal {
        AutoRefund simulated = new AutoRefund(SEPOLIA_MOCK_FORWARDER, tracker, workflowOwner, NAME);
        vm.prank(alice);
        (uint256 id, bytes32 shipment) = simulated.pay{value: 0.05 ether}(bob);
        vm.prank(carrier);
        tracker.recordFailed(shipment, "address unknown");
        require(simulated.refundablePayment(shipment) == id, "the workflow reads the payment as refundable");
        bytes32 executionId = _send(SEPOLIA_MOCK_FORWARDER, address(simulated), simulated.workflowName(), id, shipment);
        MockForwarder.TransmissionInfo memory info = IChainlinkForwarder(SEPOLIA_MOCK_FORWARDER)
            .getTransmissionInfo(address(simulated), executionId, Reports.REPORT_ID);
        require(info.success, "Chainlink's mock forwarder delivers the report");
        require(simulated.paymentOf(id).state == AutoRefund.State.Refunded, "the payment is refunded");
        require(alice.balance == 1 ether, "alice has her payment back");
        // The same report again. The KeystoneForwarder, as the tests' forwarder, refuses a report it
        // has delivered, with AlreadyAttempted. Chainlink's mock routes it again, and the escrow
        // refuses it itself, as the payment is no longer open.
        IChainlinkForwarder(SEPOLIA_MOCK_FORWARDER)
            .report(
                address(simulated),
                Reports.raw(executionId, simulated.workflowName(), workflowOwner, Reports.refund(id, shipment)),
                "",
                new bytes[](0)
            );
        require(
            !IChainlinkForwarder(SEPOLIA_MOCK_FORWARDER)
            .getTransmissionInfo(address(simulated), executionId, Reports.REPORT_ID)
            .success,
            "the escrow refuses the same report again"
        );
        require(simulated.paymentOf(id).state == AutoRefund.State.Refunded, "the payment stays refunded");
        require(alice.balance == 1 ether, "alice is refunded once");
        console.log(
            string.concat(
                "An escrow taking reports from the mock forwarder: alice pays 0.05 ether, the carrier records the ",
                "parcel as failed, and the workflow's report goes through Chainlink's mock forwarder, which records ",
                "it as delivered, with ",
                vm.toString(uint256(info.gasLimit)),
                " gas allowed. alice is refunded. Sent again, the same report is routed again by the mock forwarder, ",
                "which, unlike the KeystoneForwarder and the tests' forwarder, doesn't refuse a report it has ",
                "delivered, and records it as failed: the escrow refuses it, and alice is refunded once."
            )
        );
    }

    function _theProductionForwarderNeedsTheDON() internal {
        AutoRefund guarded = new AutoRefund(SEPOLIA_FORWARDER, tracker, workflowOwner, NAME);
        vm.prank(alice);
        (uint256 id, bytes32 shipment) = guarded.pay{value: 0.05 ether}(bob);
        vm.prank(carrier);
        tracker.recordFailed(shipment, "damaged");
        bytes memory raw =
            Reports.raw(keccak256("unsigned"), guarded.workflowName(), workflowOwner, Reports.refund(id, shipment));
        string memory refusal;
        try IChainlinkForwarder(SEPOLIA_FORWARDER).report(address(guarded), raw, "", new bytes[](0)) {
            revert("the production forwarder takes an unsigned report");
        } catch (bytes memory reason) {
            refusal = _chainlinkError(reason);
        }
        bytes32 viaMock = _send(SEPOLIA_MOCK_FORWARDER, address(guarded), guarded.workflowName(), id, shipment);
        require(
            !IChainlinkForwarder(SEPOLIA_MOCK_FORWARDER)
            .getTransmissionInfo(address(guarded), viaMock, Reports.REPORT_ID)
            .success,
            "the escrow refuses the mock forwarder's report"
        );
        // A report the receiver refused can be sent again, as the tests' forwarder allows: it's
        // routed again, and refused again.
        IChainlinkForwarder(SEPOLIA_MOCK_FORWARDER)
            .report(
                address(guarded),
                Reports.raw(viaMock, guarded.workflowName(), workflowOwner, Reports.refund(id, shipment)),
                "",
                new bytes[](0)
            );
        require(
            !IChainlinkForwarder(SEPOLIA_MOCK_FORWARDER)
            .getTransmissionInfo(address(guarded), viaMock, Reports.REPORT_ID)
            .success,
            "the escrow refuses the report sent again"
        );
        require(guarded.paymentOf(id).state == AutoRefund.State.Open, "the payment stays open");
        console.log(
            string.concat(
                "An escrow taking reports only from the KeystoneForwarder, as a deployed workflow's would: the same ",
                "report, which the DON hasn't signed, is refused by Chainlink's KeystoneForwarder with ",
                refusal,
                ", and through the mock forwarder by the escrow, with NotForwarder. The mock forwarder lets the ",
                "refused report be sent again, as the tests' forwarder does, and the escrow refuses it again. The ",
                "payment stays open, for the workflow's signed report or alice's own claim."
            )
        );
    }

    // ---------------------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------------------

    /// @dev Sends the workflow's refund report through a forwarder, and returns its execution ID.
    function _send(address via, address receiver, bytes10 name, uint256 id, bytes32 shipment)
        internal
        returns (bytes32)
    {
        return _sendAs(via, receiver, name, workflowOwner, id, shipment);
    }

    /// @dev Sends a refund report from any workflow through a forwarder, and returns its execution ID.
    function _sendAs(address via, address receiver, bytes10 name, address owner, uint256 id, bytes32 shipment)
        internal
        returns (bytes32 executionId)
    {
        executionId = keccak256(abi.encode("demo execution", ++executions));
        IChainlinkForwarder(via)
            .report(receiver, Reports.raw(executionId, name, owner, Reports.refund(id, shipment)), "", new bytes[](0));
    }

    /// @dev Whether a report reached a receiver through the local demo's forwarder.
    function _succeeded(address receiver, bytes32 executionId) internal view returns (bool) {
        return forwarder.getTransmissionInfo(receiver, executionId, Reports.REPORT_ID).success;
    }

    /// @dev Why the escrow refuses a report, by calling it as the forwarder would.
    function _refusal(bytes10 name, address owner, uint256 id, bytes32 shipment) internal returns (string memory) {
        vm.prank(address(forwarder));
        try escrow.onReport(Reports.metadata(name, owner), Reports.refund(id, shipment)) {
            revert("the escrow takes the report");
        } catch (bytes memory reason) {
            bytes4 selector = bytes4(reason);
            if (selector == AutoRefund.NotOpen.selector) return "NotOpen";
            if (selector == AutoRefund.WrongWorkflow.selector) return "WrongWorkflow";
            if (selector == AutoRefund.NotFailed.selector) return "NotFailed";
            if (selector == AutoRefund.WrongShipment.selector) return "WrongShipment";
            return vm.toString(reason);
        }
    }

    /// @dev Names an error from Chainlink's KeystoneForwarder.
    function _chainlinkError(bytes memory reason) internal pure returns (string memory) {
        bytes4 selector = bytes4(reason);
        if (selector == bytes4(keccak256("InvalidConfig(uint64)"))) return "InvalidConfig";
        if (selector == bytes4(keccak256("InvalidSignatureCount(uint256,uint256)"))) return "InvalidSignatureCount";
        if (selector == bytes4(keccak256("InvalidSigner(address)"))) return "InvalidSigner";
        if (selector == bytes4(keccak256("InvalidReport()"))) return "InvalidReport";
        return vm.toString(reason);
    }

    /// @dev An amount in ether, to two decimal places.
    function _ether(uint256 amount) internal pure returns (string memory) {
        uint256 cents = amount / 0.01 ether;
        string memory decimals =
            cents % 100 < 10 ? string.concat("0", vm.toString(cents % 100)) : vm.toString(cents % 100);
        return string.concat(vm.toString(cents / 100), ".", decimals, " ether");
    }

    /// @dev An encoded workflow name, in hexadecimal.
    function _hex10(bytes10 value) internal pure returns (string memory) {
        return vm.toString(abi.encodePacked(value));
    }
}
