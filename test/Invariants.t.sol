// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Test} from "forge-std/Test.sol";
import {AutoRefund} from "../src/AutoRefund.sol";
import {DeliveryTracker} from "../src/DeliveryTracker.sol";
import {IDeliveryTracker} from "../src/IDeliveryTracker.sol";
import {MockForwarder} from "./mocks/MockForwarder.sol";
import {Wallet} from "./mocks/Wallets.sol";
import {Reports} from "./utils/Reports.sol";

/// @notice Makes the moves the invariant tests string together: payments, the carrier's records,
/// the workflow's reports, forged reports, the payer's and payee's claims, and withdrawals. It
/// only makes moves the escrow should take, so any revert fails the run, and checks after each
/// settlement that its payout reached its owner or is kept for them. It reckons, on its own, what
/// was paid in and paid out.
contract Handler is Test {
    string internal constant NAME = "p115-auto-refund";

    AutoRefund public immutable escrow;
    DeliveryTracker public immutable tracker;
    MockForwarder public immutable forwarder;
    address public immutable carrier;
    address public immutable workflowOwner;

    /// @notice The accounts that pay and are paid: three people and two contract wallets, which
    /// can refuse payment.
    address[5] public actors;

    uint256 public paidIn;
    uint256 public refundedOut;
    uint256 public releasedOut;
    uint256 public withdrawn;
    uint256 public forgedTaken;
    mapping(uint256 id => uint256 count) public settlements;
    mapping(uint256 id => bool confirmed) public confirmedByPayer;
    uint256 internal executions;

    constructor() {
        carrier = makeAddr("carrier");
        workflowOwner = makeAddr("workflow owner");
        tracker = new DeliveryTracker(carrier);
        forwarder = new MockForwarder();
        escrow = new AutoRefund(address(forwarder), tracker, workflowOwner, NAME);
        actors[0] = makeAddr("alice");
        actors[1] = makeAddr("bob");
        actors[2] = makeAddr("carol");
        actors[3] = address(new Wallet(escrow));
        actors[4] = address(new Wallet(escrow));
    }

    // ---------------------------------------------------------------------------------------------
    // Moves
    // ---------------------------------------------------------------------------------------------

    function pay(uint256 payerSeed, uint256 payeeSeed, uint256 amount) external {
        amount = bound(amount, 1, 10 ether);
        address from = _actor(payerSeed);
        address to = _actor(payeeSeed);
        vm.deal(address(this), amount);
        if (_isWallet(from)) {
            Wallet(payable(from)).pay{value: amount}(to);
        } else {
            vm.deal(from, from.balance + amount);
            vm.prank(from);
            escrow.pay{value: amount}(to);
        }
        paidIn += amount;
    }

    function recordFailed(uint256 idSeed) external {
        (uint256 id, AutoRefund.Payment memory payment) = _payment(idSeed);
        if (id == 0 || tracker.statusOf(payment.shipment) != IDeliveryTracker.Status.Unknown) return;
        vm.prank(carrier);
        tracker.recordFailed(payment.shipment, "lost");
    }

    function recordDelivered(uint256 idSeed) external {
        (uint256 id, AutoRefund.Payment memory payment) = _payment(idSeed);
        if (id == 0 || tracker.statusOf(payment.shipment) != IDeliveryTracker.Status.Unknown) return;
        vm.prank(carrier);
        tracker.recordDelivered(payment.shipment);
    }

    /// @notice The workflow's report, sent as it would be: for a payment refundablePayment names.
    function report(uint256 idSeed) external {
        (uint256 id, AutoRefund.Payment memory payment) = _payment(idSeed);
        if (id == 0 || escrow.refundablePayment(payment.shipment) != id) return;
        bytes32 executionId = keccak256(abi.encode("execution", ++executions));
        bytes memory raw =
            Reports.raw(executionId, escrow.workflowName(), workflowOwner, Reports.refund(id, payment.shipment));
        uint256 before = _holdings(payment.payer);
        forwarder.report(address(escrow), raw, "", new bytes[](0));
        assertTrue(forwarder.getTransmissionInfo(address(escrow), executionId, Reports.REPORT_ID).success);
        _settled(id, payment.payer, before, payment.amount);
        refundedOut += payment.amount;
    }

    /// @notice A forged report: from another workflow or owner, for the wrong shipment, or sent
    /// straight to the escrow. None may be taken.
    function forgedReport(uint256 idSeed, uint256 kind, address attacker) external {
        (uint256 id, AutoRefund.Payment memory payment) = _payment(idSeed);
        bytes32 shipment = payment.shipment;
        bytes10 name = escrow.workflowName();
        address owner = workflowOwner;
        kind = kind % 4;
        if (kind == 0) owner = attacker == workflowOwner ? address(1) : attacker;
        else if (kind == 1) name = escrow.encodeWorkflowName("someone else's workflow");
        else if (kind == 2) shipment = keccak256(abi.encode(shipment));
        uint256 balance = address(escrow).balance;
        AutoRefund.State state = payment.state;

        if (kind == 3) {
            if (attacker == address(forwarder)) attacker = address(1);
            vm.prank(attacker);
            try escrow.onReport(Reports.metadata(name, owner), Reports.refund(id, shipment)) {
                forgedTaken++;
            } catch {}
        } else {
            bytes32 executionId = keccak256(abi.encode("forged", ++executions));
            forwarder.report(
                address(escrow), Reports.raw(executionId, name, owner, Reports.refund(id, shipment)), "", new bytes[](0)
            );
            if (forwarder.getTransmissionInfo(address(escrow), executionId, Reports.REPORT_ID).success) {
                forgedTaken++;
            }
        }
        assertEq(address(escrow).balance, balance);
        assertEq(uint8(escrow.paymentOf(id).state), uint8(state));
    }

    function confirmDelivery(uint256 idSeed) external {
        (uint256 id, AutoRefund.Payment memory payment) = _payment(idSeed);
        if (id == 0 || payment.state != AutoRefund.State.Open) return;
        uint256 before = _holdings(payment.payee);
        if (_isWallet(payment.payer)) {
            Wallet(payable(payment.payer)).confirmDelivery(id);
        } else {
            vm.prank(payment.payer);
            escrow.confirmDelivery(id);
        }
        _settled(id, payment.payee, before, payment.amount);
        confirmedByPayer[id] = true;
        releasedOut += payment.amount;
    }

    function claimPayment(uint256 idSeed) external {
        (uint256 id, AutoRefund.Payment memory payment) = _payment(idSeed);
        if (
            id == 0 || payment.state != AutoRefund.State.Open
                || tracker.statusOf(payment.shipment) != IDeliveryTracker.Status.Delivered
        ) return;
        uint256 before = _holdings(payment.payee);
        if (_isWallet(payment.payee)) {
            Wallet(payable(payment.payee)).claimPayment(id);
        } else {
            vm.prank(payment.payee);
            escrow.claimPayment(id);
        }
        _settled(id, payment.payee, before, payment.amount);
        releasedOut += payment.amount;
    }

    function claimRefund(uint256 idSeed) external {
        (uint256 id, AutoRefund.Payment memory payment) = _payment(idSeed);
        if (
            id == 0 || payment.state != AutoRefund.State.Open
                || tracker.statusOf(payment.shipment) != IDeliveryTracker.Status.Failed
        ) return;
        uint256 before = _holdings(payment.payer);
        if (_isWallet(payment.payer)) {
            Wallet(payable(payment.payer)).claimRefund(id);
        } else {
            vm.prank(payment.payer);
            escrow.claimRefund(id);
        }
        _settled(id, payment.payer, before, payment.amount);
        refundedOut += payment.amount;
    }

    function withdraw(uint256 actorSeed) external {
        address account = _actor(actorSeed);
        uint256 amount = escrow.owed(account);
        if (amount == 0) return;
        uint256 balance = account.balance;
        if (_isWallet(account)) {
            if (Wallet(payable(account)).refuses() || Wallet(payable(account)).burns()) return;
            Wallet(payable(account)).withdraw();
        } else {
            vm.prank(account);
            escrow.withdraw();
        }
        assertEq(account.balance, balance + amount);
        assertEq(escrow.owed(account), 0);
        withdrawn += amount;
    }

    /// @notice A contract wallet starts or stops refusing payment, or burning the gas it's given.
    function changeWallet(uint256 walletSeed, bool refuses, bool burns) external {
        Wallet wallet = Wallet(payable(actors[3 + walletSeed % 2]));
        wallet.setRefuses(refuses);
        wallet.setBurns(burns);
    }

    // ---------------------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------------------

    function actorCount() external pure returns (uint256) {
        return 5;
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % 5];
    }

    function _isWallet(address account) internal view returns (bool) {
        return account == actors[3] || account == actors[4];
    }

    /// @dev Picks a payment that exists, or none, if no payment has been made.
    function _payment(uint256 seed) internal view returns (uint256 id, AutoRefund.Payment memory payment) {
        uint256 count = escrow.paymentCount();
        if (count == 0) return (0, payment);
        id = 1 + seed % count;
        payment = escrow.paymentOf(id);
    }

    /// @dev What an account holds and is owed.
    function _holdings(address account) internal view returns (uint256) {
        return account.balance + escrow.owed(account);
    }

    /// @dev Checks a settlement: the payment's now settled, for the first time, and its payout
    /// reached its owner or is kept for them.
    function _settled(uint256 id, address recipient, uint256 before, uint256 amount) internal {
        assertTrue(escrow.paymentOf(id).state != AutoRefund.State.Open);
        assertEq(_holdings(recipient), before + amount);
        settlements[id]++;
    }
}

/// @notice Invariants of the escrow, over random sequences of the handler's moves.
contract InvariantsTest is Test {
    Handler internal handler;

    function setUp() public {
        handler = new Handler();
        targetContract(address(handler));
        bytes4[] memory moves = new bytes4[](10);
        moves[0] = Handler.pay.selector;
        moves[1] = Handler.recordFailed.selector;
        moves[2] = Handler.recordDelivered.selector;
        moves[3] = Handler.report.selector;
        moves[4] = Handler.forgedReport.selector;
        moves[5] = Handler.confirmDelivery.selector;
        moves[6] = Handler.claimPayment.selector;
        moves[7] = Handler.claimRefund.selector;
        moves[8] = Handler.withdraw.selector;
        moves[9] = Handler.changeWallet.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: moves}));
    }

    /// @notice The escrow holds exactly what it owes: the open payments, and the payouts kept for
    /// their owners to withdraw.
    function invariant_theEscrowHoldsExactlyWhatItOwes() public view {
        AutoRefund escrow = handler.escrow();
        uint256 owes;
        uint256 count = escrow.paymentCount();
        for (uint256 id = 1; id <= count; ++id) {
            AutoRefund.Payment memory payment = escrow.paymentOf(id);
            if (payment.state == AutoRefund.State.Open) owes += payment.amount;
        }
        for (uint256 i = 0; i < handler.actorCount(); ++i) {
            owes += escrow.owed(handler.actors(i));
        }
        assertEq(address(escrow).balance, owes);
    }

    /// @notice Payments and refunds balance: everything paid in is still held, or was refunded or
    /// released, by the handler's own reckoning.
    function invariant_paymentsAndRefundsBalance() public view {
        AutoRefund escrow = handler.escrow();
        uint256 open;
        uint256 count = escrow.paymentCount();
        for (uint256 id = 1; id <= count; ++id) {
            AutoRefund.Payment memory payment = escrow.paymentOf(id);
            if (payment.state == AutoRefund.State.Open) open += payment.amount;
        }
        assertEq(handler.paidIn(), open + handler.refundedOut() + handler.releasedOut());
    }

    /// @notice Each payment is settled at most once, and a refunded one's delivery failed, by the
    /// carrier's record, while a released one was confirmed by its payer or delivered.
    function invariant_eachPaymentIsSettledOnceAsItsOutcomeAllows() public view {
        AutoRefund escrow = handler.escrow();
        IDeliveryTracker tracker = handler.tracker();
        uint256 count = escrow.paymentCount();
        for (uint256 id = 1; id <= count; ++id) {
            AutoRefund.Payment memory payment = escrow.paymentOf(id);
            assertEq(handler.settlements(id), payment.state == AutoRefund.State.Open ? 0 : 1);
            if (payment.state == AutoRefund.State.Refunded) {
                assertEq(uint8(tracker.statusOf(payment.shipment)), uint8(IDeliveryTracker.Status.Failed));
            }
            if (payment.state == AutoRefund.State.Released) {
                assertTrue(
                    handler.confirmedByPayer(id)
                        || tracker.statusOf(payment.shipment) == IDeliveryTracker.Status.Delivered
                );
            }
        }
    }

    /// @notice No forged report was ever taken.
    function invariant_noForgedReportIsTaken() public view {
        assertEq(handler.forgedTaken(), 0);
    }
}
