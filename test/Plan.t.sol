// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @dev The one cheat code the plan needs, until forge-std is added.
interface Vm {
    function skip(bool skipTest) external;
}

/// @notice What the tests will cover. Each is skipped until it's built.
contract PlanTest {
    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    /// @notice A failed delivery is refunded.
    function test_a_failed_delivery_is_refunded() public {
        VM.skip(true);
    }

    /// @notice A refund happens only once.
    function test_a_refund_happens_only_once() public {
        VM.skip(true);
    }

    /// @notice A log from another contract is ignored.
    function test_a_log_from_another_contract_is_ignored() public {
        VM.skip(true);
    }

    /// @notice A forged performData refunds nothing.
    function test_a_forged_performdata_refunds_nothing() public {
        VM.skip(true);
    }

    /// @notice A confirmed payment can't be refunded.
    function test_a_confirmed_payment_can_t_be_refunded() public {
        VM.skip(true);
    }

    /// @notice Only the forwarder can perform when one is set.
    function test_only_the_forwarder_can_perform_when_one_is_set() public {
        VM.skip(true);
    }

    /// @notice Payments and refunds always balance.
    function test_payments_and_refunds_always_balance() public {
        VM.skip(true);
    }
}
