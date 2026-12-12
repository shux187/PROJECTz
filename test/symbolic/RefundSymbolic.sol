// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {AutoRefund} from "../../src/AutoRefund.sol";
import {DeliveryTracker} from "../../src/DeliveryTracker.sol";
import {MockForwarder} from "../mocks/MockForwarder.sol";

/// @notice The cheat codes the properties use, which hevm answers.
interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
}

/// @notice A party to payments, so the payer and the payee have addresses of their own.
contract Party {
    function pay(AutoRefund escrow, address payee) external payable returns (uint256 id, bytes32 shipment) {
        return escrow.pay{value: msg.value}(payee);
    }

    function claimRefund(AutoRefund escrow, uint256 id) external {
        escrow.claimRefund(id);
    }

    function confirmDelivery(AutoRefund escrow, uint256 id) external {
        escrow.confirmDelivery(id);
    }

    function claimPayment(AutoRefund escrow, uint256 id) external {
        escrow.claimPayment(id);
    }

    receive() external payable {}
}

/// @notice Properties hevm proves on the escrow's compiled bytecode, for every input. The
/// constructor makes three payments from alice to bob: 1 ether, whose delivery the carrier
/// recorded as failed; 2 ether, with no outcome yet; and 3 ether, which was delivered. So each
/// property starts from an escrow holding 6 ether, with one payment due a refund.
///
/// hevm only follows a call to an address it knows, and a payout's address is read from storage
/// by the payment's number. With a symbolic number, that address is symbolic, even on paths that
/// can't be taken, and hevm stops there. So where a property's call can reach a payout, the
/// payment's number is one of 1, 2, 3 and 7, which no payment has, each concrete on a branch of its
/// own, while every other input stays symbolic. The fuzz tests and the Echidna and Medusa harness
/// try every number.
///   bash scripts/symbolic.sh
contract RefundSymbolic {
    Vm internal constant VM = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    address internal constant OWNER = 0xb019c8FD666EB1d388F378C5f2577dc3Aa8aFaE7;
    bytes32 internal constant WORKFLOW_ID = keccak256("p115 workflow, version 1");
    uint256 internal constant PRICE = 1 ether;

    DeliveryTracker internal immutable tracker;
    MockForwarder internal immutable forwarder;
    AutoRefund internal immutable escrow;
    Party internal immutable alice;
    Party internal immutable bob;
    bytes10 internal immutable name;
    bytes32 internal immutable failedShipment;
    bytes32 internal immutable openShipment;
    bytes32 internal immutable deliveredShipment;

    constructor() {
        VM.deal(address(this), 100 ether);
        DeliveryTracker tracker_ = new DeliveryTracker(address(this));
        MockForwarder forwarder_ = new MockForwarder();
        AutoRefund escrow_ = new AutoRefund(address(forwarder_), tracker_, OWNER, "p115-auto-refund");
        Party alice_ = new Party();
        Party bob_ = new Party();
        (, bytes32 failed) = alice_.pay{value: PRICE}(escrow_, address(bob_));
        (, bytes32 open) = alice_.pay{value: 2 * PRICE}(escrow_, address(bob_));
        (, bytes32 delivered) = alice_.pay{value: 3 * PRICE}(escrow_, address(bob_));
        tracker_.recordFailed(failed, "lost");
        tracker_.recordDelivered(delivered);
        tracker = tracker_;
        forwarder = forwarder_;
        escrow = escrow_;
        alice = alice_;
        bob = bob_;
        name = escrow_.workflowName();
        failedShipment = failed;
        openShipment = open;
        deliveredShipment = delivered;
    }

    /// @notice hevm runs this contract's check_ functions.
    function IS_TEST() external pure returns (bool) {
        return true;
    }

    /// @notice For each payment, and every shipment, a report from the workflow is taken exactly
    /// when it names payment 1 with its own shipment, and then refunds alice that payment, and
    /// nothing else.
    function check_aReportRefundsOnlyThePaymentThatFailed(uint8 which, bytes32 shipment) external {
        uint256 id = pick(which);
        VM.prank(address(forwarder));
        try escrow.onReport(metadata(name, OWNER), abi.encode(id, shipment)) {
            assert(id == 1 && shipment == failedShipment);
            assert(escrow.paymentOf(1).state == AutoRefund.State.Refunded);
            assert(escrow.paymentOf(2).state == AutoRefund.State.Open);
            assert(escrow.paymentOf(3).state == AutoRefund.State.Open);
            assert(address(alice).balance == PRICE && address(bob).balance == 0);
            assert(address(escrow).balance == 5 * PRICE);
        } catch {
            assert(id != 1 || shipment != failedShipment);
            assertUnchanged();
        }
    }

    /// @notice A report from anyone but the forwarder reverts, whatever it says, and changes
    /// nothing.
    function check_onlyTheForwarderCanDeliverAReport(address caller, uint256 id, bytes32 shipment) external {
        if (caller == address(forwarder)) return;
        VM.prank(caller);
        try escrow.onReport(metadata(name, OWNER), abi.encode(id, shipment)) {
            assert(false);
        } catch {}
        assertUnchanged();
    }

    /// @notice The refund's own report, from any other workflow's name or owner, reverts and
    /// changes nothing.
    function check_onlyTheWorkflowsReportsAreTaken(address owner, bytes10 workflowName) external {
        if (owner == OWNER && workflowName == name) return;
        VM.prank(address(forwarder));
        try escrow.onReport(metadata(workflowName, owner), abi.encode(uint256(1), failedShipment)) {
            assert(false);
        } catch {}
        assertUnchanged();
    }

    /// @notice Whatever payment the payer claims a refund for, only the one whose delivery failed
    /// is refunded: the others, and one that doesn't exist, revert and change nothing.
    function check_thePayerIsRefundedOnlyForTheFailure(uint8 which) external {
        uint256 id = pick(which);
        try alice.claimRefund(escrow, id) {
            assert(id == 1);
            assert(escrow.paymentOf(1).state == AutoRefund.State.Refunded);
            assert(address(alice).balance == PRICE && address(escrow).balance == 5 * PRICE);
        } catch {
            assert(id != 1);
            assertUnchanged();
        }
    }

    /// @notice Once the failed payment is refunded, every way of settling it again reverts, and
    /// changes nothing more: another report, the payer's claim or confirmation, and the payee's
    /// claim.
    function check_aRefundedPaymentIsNeverSettledAgain(uint8 move) external {
        VM.prank(address(forwarder));
        escrow.onReport(metadata(name, OWNER), abi.encode(uint256(1), failedShipment));
        move = move % 4;
        bool settled = true;
        if (move == 0) {
            VM.prank(address(forwarder));
            try escrow.onReport(metadata(name, OWNER), abi.encode(uint256(1), failedShipment)) {}
            catch {
                settled = false;
            }
        } else if (move == 1) {
            try alice.claimRefund(escrow, 1) {}
            catch {
                settled = false;
            }
        } else if (move == 2) {
            try alice.confirmDelivery(escrow, 1) {}
            catch {
                settled = false;
            }
        } else {
            try bob.claimPayment(escrow, 1) {}
            catch {
                settled = false;
            }
        }
        assert(!settled);
        assert(escrow.paymentOf(1).state == AutoRefund.State.Refunded);
        assert(address(alice).balance == PRICE && address(bob).balance == 0);
        assert(address(escrow).balance == 5 * PRICE);
    }

    /// @notice Whoever claims a payment, only bob, the payee, takes payment 3, the one delivered:
    /// every other claim reverts and changes nothing.
    function check_onlyTheDeliveredPaymentIsClaimedByThePayee(address caller, uint8 which) external {
        uint256 id = pick(which);
        VM.prank(caller);
        try escrow.claimPayment(id) {
            assert(caller == address(bob) && id == 3);
            assert(escrow.paymentOf(3).state == AutoRefund.State.Released);
            assert(address(bob).balance == 3 * PRICE && address(escrow).balance == 3 * PRICE);
        } catch {
            assert(caller != address(bob) || id != 3);
            assertUnchanged();
        }
    }

    /// @dev A payment's number: 1, 2 or 3, or 7, which no payment has, each concrete on its own branch.
    function pick(uint8 which) internal pure returns (uint256) {
        if (which == 0) return 1;
        if (which == 1) return 2;
        if (which == 2) return 3;
        return 7;
    }

    /// @dev A report's metadata, as the forwarder slices it from the report's header.
    function metadata(bytes10 workflowName, address owner) internal pure returns (bytes memory) {
        return abi.encodePacked(WORKFLOW_ID, workflowName, owner, bytes2(0x0001));
    }

    /// @dev The escrow is just as the constructor left it.
    function assertUnchanged() internal view {
        assert(escrow.paymentOf(1).state == AutoRefund.State.Open);
        assert(escrow.paymentOf(2).state == AutoRefund.State.Open);
        assert(escrow.paymentOf(3).state == AutoRefund.State.Open);
        assert(escrow.paymentOf(1).shipment == failedShipment);
        assert(escrow.paymentOf(2).shipment == openShipment);
        assert(escrow.paymentOf(3).shipment == deliveredShipment);
        assert(address(alice).balance == 0 && address(bob).balance == 0);
        assert(address(escrow).balance == 6 * PRICE);
        assert(escrow.owed(address(alice)) == 0 && escrow.owed(address(bob)) == 0);
    }
}
