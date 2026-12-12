// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {AutoRefund} from "../../src/AutoRefund.sol";

/// @notice A contract wallet that pays into the escrow and claims from it, and can refuse the
/// native token, as some wallets do, or burn every bit of gas it's given when paid.
contract Wallet {
    AutoRefund internal immutable escrow;
    /// @notice Whether it refuses payments.
    bool public refuses;
    /// @notice Whether it burns all the gas it's given when paid.
    bool public burns;

    constructor(AutoRefund escrow_) {
        escrow = escrow_;
    }

    function setRefuses(bool refuses_) external {
        refuses = refuses_;
    }

    function setBurns(bool burns_) external {
        burns = burns_;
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
        require(!refuses, "Wallet: refuses the native token");
        if (burns) {
            while (true) {}
        }
    }
}

/// @notice A payer that tries, when it's paid, to claim the same refund again, or to settle a
/// payment of its own another way, so the tests can check that a payout can't be taken twice.
contract Reentrant {
    AutoRefund internal immutable escrow;
    uint256 internal target;
    bool internal confirm;

    constructor(AutoRefund escrow_) {
        escrow = escrow_;
    }

    function pay(address payee) external payable returns (uint256 id, bytes32 shipment) {
        return escrow.pay{value: msg.value}(payee);
    }

    /// @notice On its next payout, it calls claimRefund on id, or confirmDelivery if confirm is set.
    function aimAt(uint256 id, bool confirm_) external {
        target = id;
        confirm = confirm_;
    }

    function withdraw() external {
        escrow.withdraw();
    }

    receive() external payable {
        if (target == 0) return;
        uint256 id = target;
        target = 0;
        if (confirm) escrow.confirmDelivery(id);
        else escrow.claimRefund(id);
    }
}
