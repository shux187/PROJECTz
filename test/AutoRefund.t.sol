// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Test} from "forge-std/Test.sol";
import {AutoRefund} from "../src/AutoRefund.sol";
import {DeliveryTracker} from "../src/DeliveryTracker.sol";
import {IDeliveryTracker} from "../src/IDeliveryTracker.sol";
import {IERC165} from "../src/IERC165.sol";
import {IReceiver} from "../src/IReceiver.sol";
import {MockForwarder} from "./mocks/MockForwarder.sol";
import {Reentrant, Wallet} from "./mocks/Wallets.sol";
import {Reports} from "./utils/Reports.sol";

/// @notice The escrow's unit and fuzz tests: payments, refunds by the workflow's report and by
/// the payer, releases, forged and replayed reports, payouts that can't be pushed, and the gas a
/// refund takes. Reports reach the escrow through MockForwarder, as they would through Chainlink's
/// forwarder, built as CRE's DON builds them.
contract AutoRefundTest is Test {
    string internal constant NAME = "p115-auto-refund";
    uint256 internal constant PRICE = 1 ether;

    address internal carrier = makeAddr("carrier");
    address internal payer = makeAddr("payer");
    address internal payee = makeAddr("payee");
    address internal owner = makeAddr("workflow owner");
    address internal stranger = makeAddr("stranger");

    DeliveryTracker internal tracker;
    MockForwarder internal forwarder;
    AutoRefund internal escrow;
    /// @dev Each report gets an execution ID of its own, as each run of the workflow does.
    uint256 internal executions;

    function setUp() public {
        tracker = new DeliveryTracker(carrier);
        forwarder = new MockForwarder();
        escrow = new AutoRefund(address(forwarder), tracker, owner, NAME);
        vm.deal(payer, 100 ether);
    }

    // ---------------------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------------------

    function _pay(uint256 amount) internal returns (uint256 id, bytes32 shipment) {
        vm.prank(payer);
        return escrow.pay{value: amount}(payee);
    }

    function _fail(bytes32 shipment) internal {
        vm.prank(carrier);
        tracker.recordFailed(shipment, "address unknown");
    }

    function _deliver(bytes32 shipment) internal {
        vm.prank(carrier);
        tracker.recordDelivered(shipment);
    }

    /// @dev Delivers a report from a workflow through the forwarder, and says whether the escrow
    /// took it.
    function _deliverAs(bytes10 name, address workflowOwner, bytes memory payload) internal returns (bool) {
        bytes32 executionId = keccak256(abi.encode("execution", ++executions));
        forwarder.report(address(escrow), Reports.raw(executionId, name, workflowOwner, payload), "", new bytes[](0));
        return _transmission(address(escrow), executionId) == MockForwarder.TransmissionState.SUCCEEDED;
    }

    /// @dev What became of the report with this execution ID that was sent to a receiver.
    function _transmission(address receiver, bytes32 executionId)
        internal
        view
        returns (MockForwarder.TransmissionState)
    {
        return forwarder.getTransmissionInfo(receiver, executionId, Reports.REPORT_ID).state;
    }

    /// @dev Delivers the workflow's report refunding a payment.
    function _report(uint256 id, bytes32 shipment) internal returns (bool) {
        return _deliverAs(escrow.workflowName(), owner, Reports.refund(id, shipment));
    }

    function _state(uint256 id) internal view returns (AutoRefund.State) {
        return escrow.paymentOf(id).state;
    }

    // ---------------------------------------------------------------------------------------------
    // The plan's tests
    // ---------------------------------------------------------------------------------------------

    /// @notice A failed delivery is refunded by the workflow's report, with nobody else involved.
    function test_aFailedDeliveryIsRefunded() public {
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        _fail(shipment);
        assertEq(escrow.refundablePayment(shipment), id);
        uint256 before = payer.balance;

        vm.expectEmit(address(escrow));
        emit AutoRefund.RefundReported(id, Reports.WORKFLOW_ID);
        vm.expectEmit(address(escrow));
        emit AutoRefund.Refunded(id, payer, PRICE);
        assertTrue(_report(id, shipment));

        assertEq(payer.balance, before + PRICE);
        assertEq(address(escrow).balance, 0);
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Refunded));
        assertEq(escrow.refundablePayment(shipment), 0);
    }

    /// @notice A refund happens once, however often a report for it is delivered, and the payer
    /// can't claim it again.
    function test_aRefundHappensOnlyOnce() public {
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        _fail(shipment);
        bytes32 executionId = keccak256("the only refund");
        bytes memory raw = Reports.raw(executionId, escrow.workflowName(), owner, Reports.refund(id, shipment));
        forwarder.report(address(escrow), raw, "", new bytes[](0));
        uint256 refunded = payer.balance;
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Refunded));

        // The forwarder won't deliver the same report again.
        bytes32 transmissionId = forwarder.getTransmissionId(address(escrow), executionId, Reports.REPORT_ID);
        vm.expectRevert(abi.encodeWithSelector(MockForwarder.AlreadyAttempted.selector, transmissionId));
        forwarder.report(address(escrow), raw, "", new bytes[](0));

        // Another run of the workflow sends the same refund, which the escrow refuses.
        assertFalse(_report(id, shipment));
        bytes memory metadata = Reports.metadata(escrow.workflowName(), owner);
        vm.prank(address(forwarder));
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotOpen.selector, id));
        escrow.onReport(metadata, Reports.refund(id, shipment));

        // And so does the payer's own claim.
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotOpen.selector, id));
        escrow.claimRefund(id);

        assertEq(payer.balance, refunded);
        assertEq(address(escrow).balance, 0);
    }

    /// @notice A report from anyone but the forwarder reverts, whoever sends it and whatever it says.
    function testFuzz_onlyTheForwarderCanDeliverAReport(address caller, bytes calldata metadata, bytes calldata report)
        public
    {
        vm.assume(caller != address(forwarder));
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        _fail(shipment);
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotForwarder.selector, caller));
        escrow.onReport(metadata, report);

        // Not even a report that's right in every other way.
        bytes memory good = Reports.metadata(escrow.workflowName(), owner);
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotForwarder.selector, caller));
        escrow.onReport(good, Reports.refund(id, shipment));
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Open));
    }

    /// @notice A forged report refunds nothing: one from another workflow, its owner's or anyone's,
    /// one naming the wrong shipment, and one that's badly formed.
    function test_aForgedReportRefundsNothing() public {
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        (uint256 other, bytes32 otherShipment) = _pay(2 * PRICE);
        _fail(shipment);
        bytes10 name = escrow.workflowName();
        bytes10 otherName = escrow.encodeWorkflowName("another-workflow");
        bytes memory payload = Reports.refund(id, shipment);

        // Through the forwarder, none is taken.
        assertFalse(_deliverAs(name, stranger, payload));
        assertFalse(_deliverAs(otherName, owner, payload));
        assertFalse(_deliverAs(otherName, stranger, payload));
        assertFalse(_report(id, otherShipment));
        assertFalse(_report(other, shipment));
        assertFalse(_report(id, bytes32(0)));
        assertFalse(_report(0, bytes32(0)));
        assertFalse(_deliverAs(name, owner, bytes.concat(payload, bytes1(0))));

        // And each is refused for the reason it should be.
        vm.startPrank(address(forwarder));
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.WrongWorkflow.selector, stranger, name));
        escrow.onReport(Reports.metadata(name, stranger), payload);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.WrongWorkflow.selector, owner, otherName));
        escrow.onReport(Reports.metadata(otherName, owner), payload);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.WrongShipment.selector, id, otherShipment));
        escrow.onReport(Reports.metadata(name, owner), Reports.refund(id, otherShipment));
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.WrongShipment.selector, other, shipment));
        escrow.onReport(Reports.metadata(name, owner), Reports.refund(other, shipment));
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.WrongShipment.selector, 99, shipment));
        escrow.onReport(Reports.metadata(name, owner), Reports.refund(99, shipment));
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.BadReport.selector, 65));
        escrow.onReport(Reports.metadata(name, owner), bytes.concat(payload, bytes1(0)));
        vm.stopPrank();

        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Open));
        assertEq(uint8(_state(other)), uint8(AutoRefund.State.Open));
        assertEq(address(escrow).balance, 3 * PRICE);

        // The real report still works.
        assertTrue(_report(id, shipment));
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Refunded));
    }

    /// @notice A payment the payer has confirmed is released, and can't be refunded after, even
    /// if the carrier then records a failure.
    function test_aConfirmedPaymentCantBeRefunded() public {
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        vm.expectEmit(address(escrow));
        emit AutoRefund.Released(id, payee, PRICE);
        vm.prank(payer);
        escrow.confirmDelivery(id);
        assertEq(payee.balance, PRICE);

        _fail(shipment);
        assertEq(escrow.refundablePayment(shipment), 0);
        assertFalse(_report(id, shipment));
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotOpen.selector, id));
        escrow.claimRefund(id);
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Released));
        assertEq(address(escrow).balance, 0);
    }

    /// @notice A report for a shipment the carrier hasn't recorded as failed refunds nothing:
    /// neither one with no outcome yet, nor one that was delivered.
    function test_aReportBeforeOrWithoutAFailureRefundsNothing() public {
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        (uint256 delivered, bytes32 deliveredShipment) = _pay(PRICE);
        _deliver(deliveredShipment);
        bytes memory metadata = Reports.metadata(escrow.workflowName(), owner);

        vm.startPrank(address(forwarder));
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotFailed.selector, id));
        escrow.onReport(metadata, Reports.refund(id, shipment));
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotFailed.selector, delivered));
        escrow.onReport(metadata, Reports.refund(delivered, deliveredShipment));
        vm.stopPrank();
        assertEq(escrow.refundablePayment(shipment), 0);
        assertEq(escrow.refundablePayment(deliveredShipment), 0);
        assertEq(address(escrow).balance, 2 * PRICE);
    }

    // ---------------------------------------------------------------------------------------------
    // Replays: across escrows, across chains, and after a failed delivery
    // ---------------------------------------------------------------------------------------------

    /// @notice A report for one escrow's payment refunds nothing at another escrow, even one with
    /// the same carrier, workflow and forwarder, as each shipment's reference names its escrow.
    function test_aReportForAnotherEscrowRefundsNothing() public {
        AutoRefund second = new AutoRefund(address(forwarder), tracker, owner, NAME);
        vm.prank(payer);
        (uint256 secondId, bytes32 secondShipment) = second.pay{value: PRICE}(payee);
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        assertEq(id, secondId);
        assertTrue(shipment != secondShipment);
        _fail(shipment);

        // The first escrow's refund, sent to the second, names a shipment the second never issued.
        bytes memory raw = Reports.raw(keccak256("cross"), escrow.workflowName(), owner, Reports.refund(id, shipment));
        forwarder.report(address(second), raw, "", new bytes[](0));
        assertEq(uint8(second.paymentOf(secondId).state), uint8(AutoRefund.State.Open));
        bytes memory metadata = Reports.metadata(second.workflowName(), owner);
        vm.prank(address(forwarder));
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.WrongShipment.selector, id, shipment));
        second.onReport(metadata, Reports.refund(id, shipment));
        assertEq(second.refundablePayment(shipment), 0);
    }

    /// @notice A shipment's reference hashes the chain, the escrow and the payment's number, so a
    /// report from one chain names no payment of the same escrow's on another.
    function test_aShipmentsReferenceNamesItsChainEscrowAndPayment() public {
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        assertEq(shipment, keccak256(abi.encode(block.chainid, address(escrow), id)));
        assertEq(escrow.paymentIdOf(shipment), id);
        assertEq(escrow.paymentOf(id).shipment, shipment);

        vm.chainId(8453);
        (uint256 next, bytes32 there) = _pay(PRICE);
        assertEq(there, keccak256(abi.encode(uint256(8453), address(escrow), next)));
        assertTrue(there != keccak256(abi.encode(uint256(31337), address(escrow), next)));
    }

    /// @notice A report for the payment with the same number at an escrow at the same address on
    /// another chain refunds nothing here, even once the carrier records both shipments as failed:
    /// the shipment it names hashes the other chain, so it isn't this payment's.
    function test_aReportForTheSamePaymentOnAnotherChainRefundsNothing() public {
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        bytes32 onBase = keccak256(abi.encode(uint256(8453), address(escrow), id));
        assertTrue(onBase != shipment);
        _fail(shipment);
        _fail(onBase);

        assertFalse(_report(id, onBase));
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Open));
        bytes memory metadata = Reports.metadata(escrow.workflowName(), owner);
        vm.prank(address(forwarder));
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.WrongShipment.selector, id, onBase));
        escrow.onReport(metadata, Reports.refund(id, onBase));

        assertTrue(_report(id, shipment));
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Refunded));
    }

    /// @notice A report whose delivery failed can be delivered again, as Chainlink's forwarder
    /// allows. Here it arrives before the carrier records the failure, and fails. Delivered again
    /// once the failure is recorded, it refunds the payment, once: the refund is due by then.
    function test_aReportThatFailedCanBeDeliveredAgainOnlyWhileItsDue() public {
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        bytes32 executionId = keccak256("early");
        bytes memory raw = Reports.raw(executionId, escrow.workflowName(), owner, Reports.refund(id, shipment));
        bytes32 transmissionId = forwarder.getTransmissionId(address(escrow), executionId, Reports.REPORT_ID);

        forwarder.report(address(escrow), raw, "", new bytes[](0));
        assertEq(uint8(_transmission(address(escrow), executionId)), uint8(MockForwarder.TransmissionState.FAILED));
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Open));

        _fail(shipment);
        uint256 before = payer.balance;
        forwarder.report(address(escrow), raw, "", new bytes[](0));
        assertEq(uint8(_transmission(address(escrow), executionId)), uint8(MockForwarder.TransmissionState.SUCCEEDED));
        assertEq(payer.balance, before + PRICE);

        vm.expectRevert(abi.encodeWithSelector(MockForwarder.AlreadyAttempted.selector, transmissionId));
        forwarder.report(address(escrow), raw, "", new bytes[](0));
    }

    /// @notice The forwarder refuses a report sent with too little gas to route it, as the real one
    /// does, and records nothing, so the report can be sent again with enough.
    function test_aReportWithTooLittleGasIsRefusedAndCanBeSentAgain() public {
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        _fail(shipment);
        bytes32 executionId = keccak256("starved");
        bytes memory raw = Reports.raw(executionId, escrow.workflowName(), owner, Reports.refund(id, shipment));
        bytes32 transmissionId = forwarder.getTransmissionId(address(escrow), executionId, Reports.REPORT_ID);

        vm.expectRevert(abi.encodeWithSelector(MockForwarder.InsufficientGasForRouting.selector, transmissionId));
        forwarder.report{gas: 150_000}(address(escrow), raw, "", new bytes[](0));
        assertEq(
            uint8(_transmission(address(escrow), executionId)), uint8(MockForwarder.TransmissionState.NOT_ATTEMPTED)
        );
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Open));

        forwarder.report(address(escrow), raw, "", new bytes[](0));
        assertEq(uint8(_transmission(address(escrow), executionId)), uint8(MockForwarder.TransmissionState.SUCCEEDED));
        assertEq(payer.balance, 100 ether);
    }

    /// @notice The least gas the forwarder routes a report with is enough for the costliest refund:
    /// one to a payer whose wallet burns all the gas it's given, which the escrow keeps for them to
    /// withdraw. So no report the forwarder takes fails for want of gas.
    function test_theLeastGasTheForwarderTakesCoversTheCostliestRefund() public {
        Wallet wallet = new Wallet(escrow);
        (uint256 id, bytes32 shipment) = wallet.pay{value: PRICE}(payee);
        wallet.setBurns(true);
        _fail(shipment);
        bytes32 executionId = keccak256("least gas");
        bytes memory raw = Reports.raw(executionId, escrow.workflowName(), owner, Reports.refund(id, shipment));

        uint256 gas;
        for (gas = 150_000; gas < 300_000; gas += 1_000) {
            try forwarder.report{gas: gas}(address(escrow), raw, "", new bytes[](0)) {
                break;
            } catch (bytes memory reason) {
                assertEq(bytes4(reason), MockForwarder.InsufficientGasForRouting.selector);
            }
        }
        emit log_named_uint("least gas the forwarder routes a report with", gas);
        assertLt(gas, 300_000);
        assertEq(uint8(_transmission(address(escrow), executionId)), uint8(MockForwarder.TransmissionState.SUCCEEDED));
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Refunded));
        assertEq(escrow.owed(address(wallet)), PRICE);
    }

    // ---------------------------------------------------------------------------------------------
    // The report's form
    // ---------------------------------------------------------------------------------------------

    /// @notice Metadata of 62 bytes, without the report's ID, is taken too, as CRE's docs advise.
    function test_metadataOf62BytesIsTaken() public {
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        _fail(shipment);
        bytes memory metadata = abi.encodePacked(Reports.WORKFLOW_ID, escrow.workflowName(), owner);
        assertEq(metadata.length, 62);
        vm.prank(address(forwarder));
        escrow.onReport(metadata, Reports.refund(id, shipment));
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Refunded));
    }

    /// @notice Metadata of any length but 62 or 64 bytes is refused.
    function testFuzz_metadataOfAnyOtherLengthIsRefused(uint8 length) public {
        vm.assume(length != 62 && length != 64);
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        _fail(shipment);
        bytes memory metadata = new bytes(length);
        vm.prank(address(forwarder));
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.BadMetadata.selector, uint256(length)));
        escrow.onReport(metadata, Reports.refund(id, shipment));
    }

    /// @notice A payload of any length but 64 bytes is refused, before it's decoded.
    function testFuzz_aPayloadOfAnyOtherLengthIsRefused(bytes calldata payload) public {
        vm.assume(payload.length != 64);
        bytes memory metadata = Reports.metadata(escrow.workflowName(), owner);
        vm.prank(address(forwarder));
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.BadReport.selector, payload.length));
        escrow.onReport(metadata, payload);
    }

    /// @notice Only reports from the expected owner's workflow of the expected name are taken.
    function testFuzz_onlyTheWorkflowsReportsAreTaken(address workflowOwner, bytes10 name) public {
        vm.assume(workflowOwner != owner || name != escrow.workflowName());
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        _fail(shipment);
        assertFalse(_deliverAs(name, workflowOwner, Reports.refund(id, shipment)));
        vm.prank(address(forwarder));
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.WrongWorkflow.selector, workflowOwner, name));
        escrow.onReport(Reports.metadata(name, workflowOwner), Reports.refund(id, shipment));
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Open));
    }

    /// @notice Whatever payment and shipment a report from the right workflow names, it refunds
    /// only an open payment whose own shipment the carrier recorded as failed.
    function testFuzz_aReportRefundsOnlyAnOpenPaymentThatFailed(uint256 id, bytes32 shipment) public {
        (uint256 failed, bytes32 failedShipment) = _pay(PRICE);
        (uint256 open, bytes32 openShipment) = _pay(PRICE);
        (uint256 released, bytes32 releasedShipment) = _pay(PRICE);
        _fail(failedShipment);
        _fail(releasedShipment);
        vm.prank(payer);
        escrow.confirmDelivery(released);
        bool due = id == failed && shipment == failedShipment;

        bool taken = _report(id, shipment);
        assertEq(taken, due);
        assertEq(uint8(_state(failed)), uint8(due ? AutoRefund.State.Refunded : AutoRefund.State.Open));
        assertEq(uint8(_state(open)), uint8(AutoRefund.State.Open));
        assertEq(uint8(_state(released)), uint8(AutoRefund.State.Released));
        assertEq(address(escrow).balance, due ? PRICE : 2 * PRICE);
        assertEq(escrow.paymentIdOf(openShipment), open);
    }

    // ---------------------------------------------------------------------------------------------
    // The payer's and payee's own moves
    // ---------------------------------------------------------------------------------------------

    /// @notice The payer can claim a refund themselves once the carrier records the failure, which
    /// is only needed if the workflow hasn't, and nobody else can.
    function test_thePayerCanClaimARefundOnceDeliveryFailed() public {
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotFailed.selector, id));
        escrow.claimRefund(id);

        _fail(shipment);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotPayer.selector, id, stranger));
        escrow.claimRefund(id);
        vm.prank(payee);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotPayer.selector, id, payee));
        escrow.claimRefund(id);

        vm.expectEmit(address(escrow));
        emit AutoRefund.Refunded(id, payer, PRICE);
        vm.prank(payer);
        escrow.claimRefund(id);
        assertEq(payer.balance, 100 ether);

        // The workflow's report, coming after, refunds nothing more.
        assertFalse(_report(id, shipment));
        assertEq(payer.balance, 100 ether);
    }

    /// @notice The payee can take the payment once the carrier records the delivery, and nobody
    /// else can. Then it can't be refunded.
    function test_thePayeeCanClaimThePaymentOnceDelivered() public {
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        vm.prank(payee);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotDelivered.selector, id));
        escrow.claimPayment(id);

        _deliver(shipment);
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotPayee.selector, id, payer));
        escrow.claimPayment(id);

        vm.prank(payee);
        escrow.claimPayment(id);
        assertEq(payee.balance, PRICE);
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Released));

        vm.prank(payee);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotOpen.selector, id));
        escrow.claimPayment(id);
    }

    /// @notice Only the payer can confirm delivery, once.
    function test_onlyThePayerCanConfirmDelivery() public {
        (uint256 id,) = _pay(PRICE);
        vm.prank(payee);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotPayer.selector, id, payee));
        escrow.confirmDelivery(id);
        vm.prank(payer);
        escrow.confirmDelivery(id);
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotOpen.selector, id));
        escrow.confirmDelivery(id);
        assertEq(payee.balance, PRICE);
    }

    /// @notice A payment that doesn't exist can't be settled by anyone.
    function testFuzz_aPaymentThatDoesntExistCantBeSettled(uint256 id, address caller) public {
        vm.assume(id != 0 && caller != address(0));
        vm.startPrank(caller);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotPayer.selector, id, caller));
        escrow.confirmDelivery(id);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotPayer.selector, id, caller));
        escrow.claimRefund(id);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotPayee.selector, id, caller));
        escrow.claimPayment(id);
        vm.stopPrank();
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.None));
    }

    // ---------------------------------------------------------------------------------------------
    // Payouts
    // ---------------------------------------------------------------------------------------------

    /// @notice A payer whose wallet refuses the refund doesn't stop it: it's kept for the payer to
    /// withdraw, once the wallet takes the native token.
    function test_aRefundThePayerRefusesIsKeptForThemToWithdraw() public {
        Wallet wallet = new Wallet(escrow);
        (uint256 id, bytes32 shipment) = wallet.pay{value: PRICE}(payee);
        wallet.setRefuses(true);
        _fail(shipment);

        vm.expectEmit(address(escrow));
        emit AutoRefund.Refunded(id, address(wallet), PRICE);
        vm.expectEmit(address(escrow));
        emit AutoRefund.PayoutKept(address(wallet), PRICE);
        assertTrue(_report(id, shipment));
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Refunded));
        assertEq(escrow.owed(address(wallet)), PRICE);
        assertEq(address(escrow).balance, PRICE);

        vm.expectRevert(abi.encodeWithSelector(AutoRefund.TransferFailed.selector, address(wallet)));
        wallet.withdraw();

        wallet.setRefuses(false);
        vm.expectEmit(address(escrow));
        emit AutoRefund.Withdrawn(address(wallet), PRICE);
        wallet.withdraw();
        assertEq(address(wallet).balance, PRICE);
        assertEq(escrow.owed(address(wallet)), 0);
        assertEq(address(escrow).balance, 0);

        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NothingOwed.selector, address(wallet)));
        wallet.withdraw();
    }

    /// @notice A payee whose wallet burns all the gas it's given can't stop the release, or make
    /// it cost much more: its call has PAYOUT_GAS, and the payout is kept for it.
    function test_aPayeeThatBurnsGasCantStopTheRelease() public {
        Wallet wallet = new Wallet(escrow);
        wallet.setBurns(true);
        vm.prank(payer);
        (uint256 id,) = escrow.pay{value: PRICE}(address(wallet));

        vm.prank(payer);
        uint256 before = gasleft();
        escrow.confirmDelivery(id);
        uint256 used = before - gasleft();
        emit log_named_uint("gas to release a payment to a wallet that burns gas", used);
        assertLt(used, escrow.PAYOUT_GAS() + 80_000);
        assertEq(escrow.owed(address(wallet)), PRICE);
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Released));
    }

    /// @notice A payer that tries to claim its refund again when it's paid can't. Its own call
    /// reverts, so the refund is kept for it to withdraw.
    function test_aPayerCantTakeARefundTwiceByReentering() public {
        Reentrant reentrant = new Reentrant(escrow);
        (uint256 id, bytes32 shipment) = reentrant.pay{value: PRICE}(payee);
        _fail(shipment);
        reentrant.aimAt(id, false);
        assertTrue(_report(id, shipment));
        assertEq(uint8(_state(id)), uint8(AutoRefund.State.Refunded));
        assertEq(escrow.owed(address(reentrant)), PRICE);
        assertEq(address(reentrant).balance, 0);
        assertEq(address(escrow).balance, PRICE);

        reentrant.aimAt(0, false);
        reentrant.withdraw();
        assertEq(address(reentrant).balance, PRICE);
        assertEq(address(escrow).balance, 0);
    }

    /// @notice A payer that, when refunded, confirms delivery of another of its payments does so
    /// properly: each payment is settled once, and each payout reaches its owner.
    function test_reenteringToSettleAnotherPaymentIsHarmless() public {
        Reentrant reentrant = new Reentrant(escrow);
        (uint256 first, bytes32 firstShipment) = reentrant.pay{value: PRICE}(payee);
        (uint256 second,) = reentrant.pay{value: 2 * PRICE}(payee);
        // An account that already exists, so the nested payout fits in the payer's gas allowance.
        vm.deal(payee, 1);
        _fail(firstShipment);
        reentrant.aimAt(second, true);

        assertTrue(_report(first, firstShipment));
        assertEq(uint8(_state(first)), uint8(AutoRefund.State.Refunded));
        assertEq(uint8(_state(second)), uint8(AutoRefund.State.Released));
        assertEq(address(reentrant).balance, PRICE);
        assertEq(payee.balance, 2 * PRICE + 1);
        assertEq(escrow.owed(address(reentrant)), 0);
        assertEq(address(escrow).balance, 0);
    }

    // ---------------------------------------------------------------------------------------------
    // Payments, settings and interfaces
    // ---------------------------------------------------------------------------------------------

    /// @notice A payment is held as it was made, with a shipment reference of its own.
    function testFuzz_aPaymentIsHeldAsMade(uint96 amount, address to) public {
        vm.assume(amount > 0 && to != address(0) && to != address(escrow));
        vm.deal(payer, amount);
        bytes32 expected = keccak256(abi.encode(block.chainid, address(escrow), uint256(1)));
        vm.expectEmit(address(escrow));
        emit AutoRefund.Paid(1, payer, to, amount, expected);
        vm.prank(payer);
        (uint256 id, bytes32 shipment) = escrow.pay{value: amount}(to);

        assertEq(id, 1);
        assertEq(shipment, expected);
        AutoRefund.Payment memory payment = escrow.paymentOf(id);
        assertEq(payment.payer, payer);
        assertEq(payment.amount, amount);
        assertEq(payment.payee, to);
        assertEq(uint8(payment.state), uint8(AutoRefund.State.Open));
        assertEq(payment.shipment, shipment);
        assertEq(escrow.paymentIdOf(shipment), id);
        assertEq(escrow.paymentCount(), 1);
        assertEq(address(escrow).balance, amount);
    }

    /// @notice A payment needs a payee other than the escrow, and an amount above zero that fits in
    /// 96 bits.
    function test_aPaymentNeedsAPayeeAndAnAmount() public {
        vm.startPrank(payer);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.BadPayee.selector, address(0)));
        escrow.pay{value: PRICE}(address(0));
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.BadPayee.selector, address(escrow)));
        escrow.pay{value: PRICE}(address(escrow));
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.BadAmount.selector, 0));
        escrow.pay(payee);
        vm.stopPrank();

        uint256 tooMuch = uint256(type(uint96).max) + 1;
        vm.deal(payer, tooMuch);
        vm.prank(payer);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.BadAmount.selector, tooMuch));
        escrow.pay{value: tooMuch}(payee);
        assertEq(escrow.paymentCount(), 0);
        assertEq(address(escrow).balance, 0);
    }

    /// @notice The escrow keeps the settings it was deployed with.
    function test_theEscrowKeepsItsSettings() public view {
        assertEq(escrow.forwarder(), address(forwarder));
        assertEq(address(escrow.tracker()), address(tracker));
        assertEq(escrow.workflowOwner(), owner);
        assertEq(escrow.workflowName(), escrow.encodeWorkflowName(NAME));
        assertEq(escrow.workflowName(), bytes10("c964ef21bd"));
        assertEq(escrow.paymentCount(), 0);
    }

    /// @notice The escrow can't be deployed with a forwarder or tracker that isn't a contract, no
    /// workflow owner, or no workflow name.
    function test_theEscrowRefusesBadSettings() public {
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotAContract.selector, stranger));
        new AutoRefund(stranger, tracker, owner, NAME);
        vm.expectRevert(abi.encodeWithSelector(AutoRefund.NotAContract.selector, stranger));
        new AutoRefund(address(forwarder), IDeliveryTracker(stranger), owner, NAME);
        vm.expectRevert(AutoRefund.ZeroAddress.selector);
        new AutoRefund(address(forwarder), tracker, address(0), NAME);
        vm.expectRevert(AutoRefund.EmptyWorkflowName.selector);
        new AutoRefund(address(forwarder), tracker, owner, "");
    }

    /// @notice A workflow's name is encoded as CRE encodes it, as in its docs' own example.
    function test_aWorkflowsNameIsEncodedAsCREDoes() public view {
        // "my_workflow" -> SHA-256 -> "b76f3ae1de..." -> 0x62373666336165316465
        assertEq(escrow.encodeWorkflowName("my_workflow"), bytes10(0x62373666336165316465));
        assertEq(escrow.encodeWorkflowName("my_workflow"), bytes10("b76f3ae1de"));
    }

    /// @notice The escrow says, through ERC-165, that it takes reports, which the forwarder checks.
    function test_theEscrowSaysItTakesReports() public view {
        assertEq(type(IReceiver).interfaceId, IReceiver.onReport.selector);
        assertEq(type(IERC165).interfaceId, bytes4(0x01ffc9a7));
        assertTrue(escrow.supportsInterface(type(IReceiver).interfaceId));
        assertTrue(escrow.supportsInterface(type(IERC165).interfaceId));
        assertFalse(escrow.supportsInterface(0xffffffff));
        assertFalse(escrow.supportsInterface(0x00000000));
    }

    /// @notice refundablePayment, which the workflow reads, names only an open payment of this
    /// escrow's whose delivery the carrier recorded as failed.
    function test_refundablePaymentNamesOnlyWhatsDue() public {
        assertEq(escrow.refundablePayment(bytes32(0)), 0);
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        assertEq(escrow.refundablePayment(shipment), 0);
        _fail(shipment);
        assertEq(escrow.refundablePayment(shipment), id);
        vm.prank(payer);
        escrow.claimRefund(id);
        assertEq(escrow.refundablePayment(shipment), 0);

        bytes32 foreign = keccak256(abi.encode(block.chainid, stranger, uint256(1)));
        _fail(foreign);
        assertEq(escrow.refundablePayment(foreign), 0);
    }

    // ---------------------------------------------------------------------------------------------
    // Gas, and the mock forwarder itself
    // ---------------------------------------------------------------------------------------------

    /// @notice A refund's report takes well under the least gas limit the workflow's config takes,
    /// 300,000, which also has to cover the real forwarder's checks of the DON's signatures.
    function test_aRefundsReportTakesLittleGas() public {
        (uint256 id, bytes32 shipment) = _pay(PRICE);
        _fail(shipment);
        bytes32 executionId = keccak256("gas");
        bytes memory raw = Reports.raw(executionId, escrow.workflowName(), owner, Reports.refund(id, shipment));

        uint256 before = gasleft();
        forwarder.report(address(escrow), raw, "", new bytes[](0));
        uint256 used = before - gasleft();
        emit log_named_uint("gas for a refund's report, through the mock forwarder", used);
        assertEq(uint8(_transmission(address(escrow), executionId)), uint8(MockForwarder.TransmissionState.SUCCEEDED));
        assertLt(used, 150_000);
    }

    /// @notice The mock forwarder, like the real one, delivers only to a contract that says through
    /// ERC-165 that it takes reports, and won't try again once it found one doesn't. It refuses a
    /// report shorter than its header, and only it may route a report.
    function test_theForwarderDeliversOnlyToReceivers() public {
        bytes32 executionId = keccak256("nowhere");
        bytes memory raw =
            Reports.raw(executionId, escrow.workflowName(), owner, Reports.refund(1, bytes32(uint256(1))));
        forwarder.report(address(tracker), raw, "", new bytes[](0));
        assertEq(
            uint8(_transmission(address(tracker), executionId)), uint8(MockForwarder.TransmissionState.INVALID_RECEIVER)
        );
        assertEq(forwarder.getTransmitter(address(tracker), executionId, Reports.REPORT_ID), address(this));
        forwarder.report(stranger, raw, "", new bytes[](0));
        assertEq(uint8(_transmission(stranger, executionId)), uint8(MockForwarder.TransmissionState.INVALID_RECEIVER));

        bytes32 transmissionId = forwarder.getTransmissionId(stranger, executionId, Reports.REPORT_ID);
        vm.expectRevert(abi.encodeWithSelector(MockForwarder.AlreadyAttempted.selector, transmissionId));
        forwarder.report(stranger, raw, "", new bytes[](0));
        vm.expectRevert(MockForwarder.InvalidReport.selector);
        forwarder.report(address(escrow), new bytes(108), "", new bytes[](0));
        vm.expectRevert(MockForwarder.UnauthorizedForwarder.selector);
        forwarder.route(transmissionId, address(this), address(escrow), "", "");
        assertEq(
            uint8(_transmission(address(escrow), executionId)), uint8(MockForwarder.TransmissionState.NOT_ATTEMPTED)
        );
    }
}
