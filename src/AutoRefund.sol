// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {IDeliveryTracker} from "./IDeliveryTracker.sol";
import {IERC165} from "./IERC165.sol";
import {IReceiver} from "./IReceiver.sol";

/// @title AutoRefund
/// @notice An escrow for payments in the network's native token, which refunds a payment by itself
/// when its delivery fails. Each payment gets a shipment reference, which the seller gives the
/// carrier. The carrier records each delivery's outcome in its own contract, a DeliveryTracker,
/// which knows nothing of the escrow. A Chainlink CRE workflow watches that contract's
/// DeliveryFailed events, and for each one about an open payment of this escrow's, it sends a
/// report through Chainlink's forwarder that refunds the payer. Nobody has to do anything.
///
/// A payment is settled once: refunded to its payer, or released to its payee. It's refunded only
/// once the carrier has recorded that its delivery failed, by the workflow's report or by the
/// payer, if the workflow hasn't. It's released when the payer confirms delivery, or to the payee
/// once the carrier has recorded the delivery.
/// @dev The escrow takes nothing in a report on trust. It checks that the report came through the
/// forwarder, from the expected workflow, that it names one of its own payments with that
/// payment's shipment, and that the carrier recorded the failure. A report can only name a payment
/// on the chain and escrow that issued its shipment, as each shipment's reference hashes both.
/// Payouts are pushed with a fixed allowance of gas, and one that fails is kept for its owner to
/// withdraw, so no payer or payee can stop a payment being settled.
contract AutoRefund is IReceiver {
    /// @notice Where a payment stands. None is a payment that doesn't exist.
    enum State {
        None,
        Open,
        Released,
        Refunded
    }

    /// @notice A payment, and the shipment it pays for.
    struct Payment {
        address payer;
        uint96 amount;
        address payee;
        State state;
        bytes32 shipment;
    }

    /// @notice The gas a payout's call may use. A payer or payee whose contract needs more, or
    /// reverts, has the payout kept for it to withdraw.
    uint256 public constant PAYOUT_GAS = 50_000;
    /// @notice The metadata KeystoneForwarder passes: the workflow's ID, encoded name and owner, and
    /// the report's ID.
    uint256 public constant METADATA_LENGTH = 64;
    /// @notice The metadata other tools pass, without the report's ID.
    uint256 public constant SHORT_METADATA_LENGTH = 62;
    /// @notice A refund's report: a payment's number and its shipment, 32 bytes each.
    uint256 public constant REPORT_LENGTH = 64;

    /// @notice Chainlink's forwarder, the only address that can deliver reports.
    address public immutable forwarder;
    /// @notice The carrier's contract, whose records decide the payments.
    IDeliveryTracker public immutable tracker;
    /// @notice The owner of the workflow whose reports are accepted.
    address public immutable workflowOwner;
    /// @notice The name of the workflow whose reports are accepted, encoded as CRE puts it in a
    /// report's metadata.
    bytes10 public immutable workflowName;

    /// @notice How many payments have been made. They're numbered from 1.
    uint256 public paymentCount;
    /// @notice The payment each shipment reference belongs to, or 0 if it's none of this escrow's.
    mapping(bytes32 shipment => uint256 id) public paymentIdOf;
    /// @notice What's owed to each account whose payout couldn't be pushed, for it to withdraw.
    mapping(address account => uint256 amount) public owed;

    mapping(uint256 id => Payment payment) private _payments;

    /// @notice Emitted when a payment is made.
    /// @param id The payment's number.
    /// @param payer Who paid, and who any refund goes to.
    /// @param payee Who the payment is released to.
    /// @param amount How much was paid, in wei.
    /// @param shipment The reference the seller gives the carrier for this payment's shipment.
    event Paid(uint256 indexed id, address indexed payer, address indexed payee, uint256 amount, bytes32 shipment);
    /// @notice Emitted when a payment is released to its payee.
    event Released(uint256 indexed id, address indexed payee, uint256 amount);
    /// @notice Emitted when a payment is refunded to its payer.
    event Refunded(uint256 indexed id, address indexed payer, uint256 amount);
    /// @notice Emitted when a workflow's report refunds a payment, before its Refunded event.
    /// @param workflowId The ID of the workflow's version that sent the report.
    event RefundReported(uint256 indexed id, bytes32 indexed workflowId);
    /// @notice Emitted when a payout couldn't be pushed, and is kept for the account to withdraw.
    event PayoutKept(address indexed account, uint256 amount);
    /// @notice Emitted when an account withdraws what it's owed.
    event Withdrawn(address indexed account, uint256 amount);

    /// @notice The forwarder and the tracker must be contracts.
    error NotAContract(address account);
    /// @notice The workflow's owner can't be the zero address.
    error ZeroAddress();
    /// @notice The workflow's name can't be empty.
    error EmptyWorkflowName();
    /// @notice A payee can't be the zero address, or the escrow.
    error BadPayee(address payee);
    /// @notice A payment must be more than zero, and fit in 96 bits.
    error BadAmount(uint256 amount);
    /// @notice Only the payment's payer can do this.
    error NotPayer(uint256 id, address caller);
    /// @notice Only the payment's payee can do this.
    error NotPayee(uint256 id, address caller);
    /// @notice The payment doesn't exist, or is already settled.
    error NotOpen(uint256 id);
    /// @notice The carrier hasn't recorded that the payment's delivery failed.
    error NotFailed(uint256 id);
    /// @notice The carrier hasn't recorded that the payment's shipment was delivered.
    error NotDelivered(uint256 id);
    /// @notice Only the forwarder can deliver reports.
    error NotForwarder(address caller);
    /// @notice A report's metadata must be 62 or 64 bytes.
    error BadMetadata(uint256 length);
    /// @notice The report came from another workflow.
    error WrongWorkflow(address owner, bytes10 name);
    /// @notice A report's payload must be 64 bytes: a payment's number and its shipment.
    error BadReport(uint256 length);
    /// @notice The shipment isn't that payment's.
    error WrongShipment(uint256 id, bytes32 shipment);
    /// @notice The account is owed nothing.
    error NothingOwed(address account);
    /// @notice The withdrawal's transfer failed.
    error TransferFailed(address account);

    /// @param forwarder_ Chainlink's forwarder on this chain: KeystoneForwarder, or the mock one
    /// for simulations.
    /// @param tracker_ The carrier's contract.
    /// @param workflowOwner_ The owner of the workflow whose reports are accepted.
    /// @param workflowName_ That workflow's name, in plain text, which is encoded as CRE does.
    constructor(
        // The code-length check below refuses the zero address, which has no code.
        // forge-lint: disable-next-line(missing-zero-check)
        address forwarder_,
        IDeliveryTracker tracker_,
        address workflowOwner_,
        string memory workflowName_
    ) {
        if (forwarder_.code.length == 0) revert NotAContract(forwarder_);
        if (address(tracker_).code.length == 0) revert NotAContract(address(tracker_));
        if (workflowOwner_ == address(0)) revert ZeroAddress();
        if (bytes(workflowName_).length == 0) revert EmptyWorkflowName();
        forwarder = forwarder_;
        tracker = tracker_;
        workflowOwner = workflowOwner_;
        workflowName = encodeWorkflowName(workflowName_);
    }

    /// @notice Pays into the escrow for goods the payee will send.
    /// @param payee Who the payment is released to.
    /// @return id The payment's number.
    /// @return shipment The reference the seller gives the carrier for this payment's shipment.
    function pay(address payee) external payable returns (uint256 id, bytes32 shipment) {
        if (payee == address(0) || payee == address(this)) revert BadPayee(payee);
        if (msg.value == 0 || msg.value > type(uint96).max) revert BadAmount(msg.value);
        id = ++paymentCount;
        shipment = keccak256(abi.encode(block.chainid, address(this), id));
        _payments[id] = Payment({
            payer: msg.sender,
            // forge-lint: disable-next-line(unsafe-typecast)
            amount: uint96(msg.value), // msg.value fits, as checked above.
            payee: payee,
            state: State.Open,
            shipment: shipment
        });
        paymentIdOf[shipment] = id;
        emit Paid(id, msg.sender, payee, msg.value, shipment);
    }

    /// @notice The payer confirms the delivery, which releases the payment to the payee.
    /// @param id The payment's number.
    function confirmDelivery(uint256 id) external {
        Payment storage payment = _payments[id];
        if (msg.sender != payment.payer) revert NotPayer(id, msg.sender);
        _release(id, payment);
    }

    /// @notice The payee takes the payment, once the carrier has recorded the delivery.
    /// @param id The payment's number.
    function claimPayment(uint256 id) external {
        Payment storage payment = _payments[id];
        if (msg.sender != payment.payee) revert NotPayee(id, msg.sender);
        if (tracker.statusOf(payment.shipment) != IDeliveryTracker.Status.Delivered) revert NotDelivered(id);
        _release(id, payment);
    }

    /// @notice The payer takes a refund, once the carrier has recorded that delivery failed. The
    /// workflow refunds the payer by itself, so this is only needed if it hasn't.
    /// @param id The payment's number.
    function claimRefund(uint256 id) external {
        Payment storage payment = _payments[id];
        if (msg.sender != payment.payer) revert NotPayer(id, msg.sender);
        _refund(id, payment);
    }

    /// @notice Takes a report from the workflow, through Chainlink's forwarder, which refunds a
    /// payment whose delivery the carrier has recorded as failed.
    /// @param metadata The report's metadata: the workflow's ID, encoded name and owner, and the
    /// report's ID.
    /// @param report abi.encode(uint256 id, bytes32 shipment): the payment and its shipment.
    function onReport(bytes calldata metadata, bytes calldata report) external {
        if (msg.sender != forwarder) revert NotForwarder(msg.sender);
        uint256 length = metadata.length;
        if (length != METADATA_LENGTH && length != SHORT_METADATA_LENGTH) revert BadMetadata(length);
        bytes10 name = bytes10(metadata[32:42]);
        address owner = address(bytes20(metadata[42:SHORT_METADATA_LENGTH]));
        if (owner != workflowOwner || name != workflowName) revert WrongWorkflow(owner, name);
        if (report.length != REPORT_LENGTH) revert BadReport(report.length);
        (uint256 id, bytes32 shipment) = abi.decode(report, (uint256, bytes32));
        Payment storage payment = _payments[id];
        if (shipment == bytes32(0) || shipment != payment.shipment) revert WrongShipment(id, shipment);
        emit RefundReported(id, bytes32(metadata[0:32]));
        _refund(id, payment);
    }

    /// @notice Withdraws what the caller is owed, from payouts that couldn't be pushed.
    function withdraw() external {
        uint256 amount = owed[msg.sender];
        if (amount == 0) revert NothingOwed(msg.sender);
        owed[msg.sender] = 0;
        emit Withdrawn(msg.sender, amount);
        (bool sent,) = msg.sender.call{value: amount}("");
        if (!sent) revert TransferFailed(msg.sender);
    }

    /// @notice A payment, and the shipment it pays for.
    /// @param id The payment's number.
    /// @return payment Its payer, amount, payee, state and shipment. A payment that doesn't
    /// exist is all zeros, with the state None.
    function paymentOf(uint256 id) external view returns (Payment memory payment) {
        return _payments[id];
    }

    /// @notice The payment the workflow should refund for a shipment that failed: the open payment
    /// of this escrow's with that shipment, if the carrier has recorded the failure, or 0.
    /// @param shipment The shipment's reference.
    /// @return id The payment's number, or 0 if there's nothing to refund.
    function refundablePayment(bytes32 shipment) external view returns (uint256 id) {
        id = paymentIdOf[shipment];
        if (
            id == 0 || _payments[id].state != State.Open || tracker.statusOf(shipment) != IDeliveryTracker.Status.Failed
        ) {
            return 0;
        }
    }

    /// @notice Whether the escrow implements an interface: it does IReceiver and ERC-165.
    /// @param interfaceId The interface's ERC-165 identifier.
    /// @return supported True for IReceiver and IERC165.
    function supportsInterface(bytes4 interfaceId) external pure returns (bool supported) {
        return interfaceId == type(IReceiver).interfaceId || interfaceId == type(IERC165).interfaceId;
    }

    /// @notice A workflow's name, encoded as CRE puts it in a report's metadata: the first ten
    /// characters of the SHA-256 hash of the name, in lowercase hexadecimal, as bytes.
    /// @param name The workflow's name, in plain text.
    /// @return encoded The ten characters, such as "b76f3ae1de" for "my_workflow".
    function encodeWorkflowName(string memory name) public pure returns (bytes10 encoded) {
        bytes32 hash = sha256(bytes(name));
        bytes16 digits = "0123456789abcdef";
        bytes memory text = new bytes(10);
        for (uint256 i = 0; i < 5; ++i) {
            text[2 * i] = digits[uint8(hash[i]) >> 4];
            text[2 * i + 1] = digits[uint8(hash[i]) & 0x0f];
        }
        // casting to bytes10 is safe: text is exactly ten bytes long
        // forge-lint: disable-next-line(unsafe-typecast)
        encoded = bytes10(text);
    }

    /// @dev Refunds an open payment to its payer, if the carrier recorded that delivery failed.
    function _refund(uint256 id, Payment storage payment) private {
        if (payment.state != State.Open) revert NotOpen(id);
        if (tracker.statusOf(payment.shipment) != IDeliveryTracker.Status.Failed) revert NotFailed(id);
        payment.state = State.Refunded;
        address payer = payment.payer;
        uint256 amount = payment.amount;
        emit Refunded(id, payer, amount);
        _payOut(payer, amount);
    }

    /// @dev Releases an open payment to its payee.
    function _release(uint256 id, Payment storage payment) private {
        if (payment.state != State.Open) revert NotOpen(id);
        payment.state = State.Released;
        address payee = payment.payee;
        uint256 amount = payment.amount;
        emit Released(id, payee, amount);
        _payOut(payee, amount);
    }

    /// @dev Pushes a payout with PAYOUT_GAS, or keeps it for the account to withdraw if that fails.
    /// The call copies nothing it returns, so the account can't make the payout cost more than its
    /// allowance of gas.
    function _payOut(address account, uint256 amount) private {
        uint256 allowance = PAYOUT_GAS;
        bool sent;
        assembly ("memory-safe") {
            sent := call(allowance, account, amount, 0, 0, 0, 0)
        }
        if (!sent) {
            // Both follow the call only when it failed, and a failed call's own changes and events
            // are undone, so nothing the account did in it can come before them.
            owed[account] += amount;
            // forge-lint: disable-next-line(reentrancy-events)
            emit PayoutKept(account, amount);
        }
    }
}
