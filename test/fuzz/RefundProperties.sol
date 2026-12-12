// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {AutoRefund} from "../../src/AutoRefund.sol";
import {DeliveryTracker} from "../../src/DeliveryTracker.sol";
import {IDeliveryTracker} from "../../src/IDeliveryTracker.sol";
import {MockForwarder} from "../mocks/MockForwarder.sol";
import {Reports} from "../utils/Reports.sol";

/// @notice The cheat code the harness uses, which Echidna and Medusa answer.
interface Vm {
    function deal(address account, uint256 balance) external;
}

/// @notice A party to payments: a contract that pays, confirms, claims and withdraws, so each
/// party has an address of its own. It can be set to refuse the native token, as some wallets do.
contract Party {
    AutoRefund internal immutable escrow;
    bool public refuses;

    constructor(AutoRefund escrow_) {
        escrow = escrow_;
    }

    function setRefuses(bool refuses_) external {
        refuses = refuses_;
    }

    function pay(address payee) external payable returns (uint256 id, bytes32 shipment) {
        return escrow.pay{value: msg.value}(payee);
    }

    function confirmDelivery(uint256 id) external {
        escrow.confirmDelivery(id);
    }

    function claimPayment(uint256 id) external {
        escrow.claimPayment(id);
    }

    function claimRefund(uint256 id) external {
        escrow.claimRefund(id);
    }

    function withdraw() external {
        escrow.withdraw();
    }

    receive() external payable {
        require(!refuses, "Party: refuses the native token");
    }
}

/// @notice Properties of the escrow for Echidna and Medusa, in assertion mode. Each function makes
/// one move: a payment, the carrier's record of a delivery, the workflow's report, a forged report,
/// a confirmation, a claim, a withdrawal, or a party starting or stopping refusing the native
/// token. Each checks that the escrow took the move exactly when it should have, and what it did,
/// and then that the books balance: the escrow holds exactly the open payments, by the harness's
/// own reckoning, and the payouts it kept. The harness is the carrier, and reports reach the
/// escrow through the mock forwarder, built as CRE's DON builds them.
///   echidna test/fuzz/RefundProperties.sol --contract RefundProperties --config echidna.yaml
///   medusa fuzz --config medusa.json
contract RefundProperties {
    Vm internal constant VM = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    string internal constant NAME = "p115-auto-refund";
    address internal constant WORKFLOW_OWNER = 0xb019c8FD666EB1d388F378C5f2577dc3Aa8aFaE7;
    uint256 internal constant MAX_PAYMENT = 10 ether;

    DeliveryTracker internal immutable tracker;
    MockForwarder internal immutable forwarder;
    AutoRefund internal immutable escrow;
    Party[3] internal parties;

    /// @notice What the open payments come to, by the harness's own reckoning.
    uint256 internal held;
    /// @notice The payments their payers confirmed.
    mapping(uint256 id => bool confirmed) internal confirmedByPayer;
    /// @notice How many reports have been sent, so each has an execution ID of its own.
    uint256 internal executions;

    constructor() {
        VM.deal(address(this), 1_000_000 ether);
        tracker = new DeliveryTracker(address(this));
        forwarder = new MockForwarder();
        escrow = new AutoRefund(address(forwarder), tracker, WORKFLOW_OWNER, NAME);
        for (uint256 i = 0; i < 3; i++) {
            parties[i] = new Party(escrow);
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Moves
    // ---------------------------------------------------------------------------------------------

    /// @notice A payment, taken exactly when it's more than zero and its payee isn't the escrow.
    function pay(uint8 from, uint8 to, uint256 amount) external {
        Party payer = parties[from % 3];
        address payee = to % 4 == 3 ? address(escrow) : address(parties[to % 3]);
        amount = amount % MAX_PAYMENT;
        uint256 count = escrow.paymentCount();
        try payer.pay{value: amount}(payee) returns (uint256 id, bytes32 shipment) {
            assert(amount > 0 && payee != address(escrow));
            assert(id == count + 1 && escrow.paymentCount() == id);
            assert(shipment == keccak256(abi.encode(block.chainid, address(escrow), id)));
            assert(escrow.paymentIdOf(shipment) == id);
            AutoRefund.Payment memory payment = escrow.paymentOf(id);
            assert(payment.payer == address(payer) && payment.payee == payee && payment.amount == amount);
            assert(payment.state == AutoRefund.State.Open && payment.shipment == shipment);
            held += amount;
        } catch {
            assert(amount == 0 || payee == address(escrow));
            assert(escrow.paymentCount() == count);
        }
        checkBooks();
    }

    /// @notice The carrier records a delivery's outcome, taken exactly when it has none yet.
    function recordOutcome(uint256 idSeed, bool failed) external {
        (uint256 id, AutoRefund.Payment memory payment) = pick(idSeed);
        if (id == 0) return;
        bool unknown = tracker.statusOf(payment.shipment) == IDeliveryTracker.Status.Unknown;
        if (failed) {
            try tracker.recordFailed(payment.shipment, "lost") {
                assert(unknown);
            } catch {
                assert(!unknown);
            }
        } else {
            try tracker.recordDelivered(payment.shipment) {
                assert(unknown);
            } catch {
                assert(!unknown);
            }
        }
        checkBooks();
    }

    /// @notice The workflow's report for a payment, taken exactly when the payment is open and the
    /// carrier recorded that its delivery failed, which is when refundablePayment names it.
    function report(uint256 idSeed) external {
        (uint256 id, AutoRefund.Payment memory payment) = pick(idSeed);
        if (id == 0) return;
        bool due = payment.state == AutoRefund.State.Open
            && tracker.statusOf(payment.shipment) == IDeliveryTracker.Status.Failed;
        assert(due == (escrow.refundablePayment(payment.shipment) == id));
        uint256 before = holdings(payment.payer);
        bool taken = deliver(escrow.workflowName(), WORKFLOW_OWNER, Reports.refund(id, payment.shipment));
        assert(taken == due);
        if (taken) {
            settled(id, AutoRefund.State.Refunded, payment.payer, before, payment.amount);
        } else {
            assert(escrow.paymentOf(id).state == payment.state);
        }
        checkBooks();
    }

    /// @notice A forged report: from another owner's workflow, or another workflow of the owner's,
    /// naming another payment's shipment, a payment that doesn't exist, or a payload that's too
    /// long, or sent straight to the escrow. None is ever taken, and none changes anything.
    function forgedReport(uint256 idSeed, uint8 kind, address forger, bytes32 noise) external {
        (uint256 picked, AutoRefund.Payment memory payment) = pick(idSeed);
        uint256 id = picked;
        bytes10 name = escrow.workflowName();
        address owner = WORKFLOW_OWNER;
        bytes32 shipment = payment.shipment;
        bytes memory payload;
        kind = kind % 6;
        if (kind == 0) owner = forger == WORKFLOW_OWNER ? address(1) : forger;
        else if (kind == 1) name = escrow.encodeWorkflowName("someone else's workflow");
        else if (kind == 2) shipment = noise == shipment ? ~noise : noise;
        else if (kind == 3) id = escrow.paymentCount() + 1 + uint256(noise) % 100;
        if (kind == 4) payload = bytes.concat(Reports.refund(id, shipment), bytes1(0));
        else payload = Reports.refund(id, shipment);
        uint256 balance = address(escrow).balance;

        if (kind == 5) {
            // Straight to the escrow, from the harness rather than the forwarder.
            try escrow.onReport(Reports.metadata(name, owner), payload) {
                assert(false);
            } catch {}
        } else {
            assert(!deliver(name, owner, payload));
        }
        assert(address(escrow).balance == balance);
        if (picked != 0) assert(escrow.paymentOf(picked).state == payment.state);
        checkBooks();
    }

    /// @notice A confirmation, taken exactly when it's the payer's and the payment is open.
    function confirmDelivery(uint256 idSeed, uint8 who) external {
        (uint256 id, AutoRefund.Payment memory payment) = pick(idSeed);
        Party caller = parties[who % 3];
        uint256 before = holdings(payment.payee);
        try caller.confirmDelivery(id) {
            assert(address(caller) == payment.payer && payment.state == AutoRefund.State.Open);
            confirmedByPayer[id] = true;
            settled(id, AutoRefund.State.Released, payment.payee, before, payment.amount);
        } catch {
            assert(address(caller) != payment.payer || payment.state != AutoRefund.State.Open);
        }
        checkBooks();
    }

    /// @notice The payee's claim, taken exactly when it's the payee's, the payment is open and the
    /// carrier recorded the delivery.
    function claimPayment(uint256 idSeed, uint8 who) external {
        (uint256 id, AutoRefund.Payment memory payment) = pick(idSeed);
        Party caller = parties[who % 3];
        bool delivered = tracker.statusOf(payment.shipment) == IDeliveryTracker.Status.Delivered;
        uint256 before = holdings(payment.payee);
        try caller.claimPayment(id) {
            assert(address(caller) == payment.payee && payment.state == AutoRefund.State.Open && delivered);
            settled(id, AutoRefund.State.Released, payment.payee, before, payment.amount);
        } catch {
            assert(address(caller) != payment.payee || payment.state != AutoRefund.State.Open || !delivered);
        }
        checkBooks();
    }

    /// @notice The payer's claim of a refund, taken exactly when it's the payer's, the payment is
    /// open and the carrier recorded that delivery failed.
    function claimRefund(uint256 idSeed, uint8 who) external {
        (uint256 id, AutoRefund.Payment memory payment) = pick(idSeed);
        Party caller = parties[who % 3];
        bool failed = tracker.statusOf(payment.shipment) == IDeliveryTracker.Status.Failed;
        uint256 before = holdings(payment.payer);
        try caller.claimRefund(id) {
            assert(address(caller) == payment.payer && payment.state == AutoRefund.State.Open && failed);
            settled(id, AutoRefund.State.Refunded, payment.payer, before, payment.amount);
        } catch {
            assert(address(caller) != payment.payer || payment.state != AutoRefund.State.Open || !failed);
        }
        checkBooks();
    }

    /// @notice A withdrawal, taken exactly when the party is owed something and takes the native
    /// token. It pays the party all it's owed.
    function withdraw(uint8 who) external {
        Party party = parties[who % 3];
        uint256 amount = escrow.owed(address(party));
        uint256 balance = address(party).balance;
        try party.withdraw() {
            assert(amount > 0 && !party.refuses());
            assert(address(party).balance == balance + amount && escrow.owed(address(party)) == 0);
        } catch {
            assert(amount == 0 || party.refuses());
            assert(escrow.owed(address(party)) == amount);
        }
        checkBooks();
    }

    /// @notice A party starts or stops refusing the native token.
    function setRefuses(uint8 who, bool refuses) external {
        parties[who % 3].setRefuses(refuses);
    }

    // ---------------------------------------------------------------------------------------------
    // Checks
    // ---------------------------------------------------------------------------------------------

    /// @notice Every payment is as its outcome allows: one refunded had its delivery fail, and one
    /// released was confirmed by its payer or delivered.
    function checkPayments() external view {
        uint256 count = escrow.paymentCount();
        uint256 open;
        for (uint256 id = 1; id <= count; id++) {
            AutoRefund.Payment memory payment = escrow.paymentOf(id);
            IDeliveryTracker.Status status = tracker.statusOf(payment.shipment);
            if (payment.state == AutoRefund.State.Open) open += payment.amount;
            if (payment.state == AutoRefund.State.Refunded) assert(status == IDeliveryTracker.Status.Failed);
            if (payment.state == AutoRefund.State.Released) {
                assert(confirmedByPayer[id] || status == IDeliveryTracker.Status.Delivered);
            }
            assert(payment.state != AutoRefund.State.None && escrow.paymentIdOf(payment.shipment) == id);
        }
        assert(open == held);
    }

    /// @dev The escrow holds exactly the open payments and the payouts it kept.
    function checkBooks() internal view {
        uint256 kept;
        for (uint256 i = 0; i < 3; i++) {
            kept += escrow.owed(address(parties[i]));
        }
        assert(address(escrow).balance == held + kept);
    }

    /// @dev Checks a settlement: the payment's now in its new state, its payout reached its owner
    /// or is kept for them, and it's no longer held.
    function settled(uint256 id, AutoRefund.State state, address recipient, uint256 before, uint256 amount) internal {
        assert(escrow.paymentOf(id).state == state);
        assert(holdings(recipient) == before + amount);
        held -= amount;
    }

    /// @dev Delivers a report through the forwarder, with an execution ID of its own, and says
    /// whether the escrow took it.
    function deliver(bytes10 name, address owner, bytes memory payload) internal returns (bool) {
        bytes32 executionId = keccak256(abi.encode("execution", ++executions));
        forwarder.report(address(escrow), Reports.raw(executionId, name, owner, payload), "", new bytes[](0));
        return forwarder.getTransmissionInfo(address(escrow), executionId, Reports.REPORT_ID).success;
    }

    /// @dev Picks a payment that exists, or none, if none has been made.
    function pick(uint256 seed) internal view returns (uint256 id, AutoRefund.Payment memory payment) {
        uint256 count = escrow.paymentCount();
        if (count == 0) return (0, payment);
        id = 1 + seed % count;
        payment = escrow.paymentOf(id);
    }

    /// @dev What an account holds, and is owed by the escrow.
    function holdings(address account) internal view returns (uint256) {
        return account.balance + escrow.owed(account);
    }
}
