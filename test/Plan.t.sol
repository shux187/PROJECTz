// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @dev The one cheat code the plan needs, until forge-std is added.
interface Vm {
    function skip(bool skipTest) external;
}

/// @notice What the tests will cover. Each is skipped until it's built.
contract PlanTest {
    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    /// @notice Only the coordinator can fulfil a request.
    function test_only_the_coordinator_can_fulfil_a_request() public {
        VM.skip(true);
    }

    /// @notice A draw before it is due is refused.
    function test_a_draw_before_it_is_due_is_refused() public {
        VM.skip(true);
    }

    /// @notice No entry is taken while drawing.
    function test_no_entry_is_taken_while_drawing() public {
        VM.skip(true);
    }

    /// @notice The winner can always withdraw.
    function test_the_winner_can_always_withdraw() public {
        VM.skip(true);
    }

    /// @notice A contract that refuses ether blocks nobody else.
    function test_a_contract_that_refuses_ether_blocks_nobody_else() public {
        VM.skip(true);
    }

    /// @notice Draws over ten thousand words are uniform by chi squared.
    function test_draws_over_ten_thousand_words_are_uniform_by_chi_squared() public {
        VM.skip(true);
    }

    /// @notice The mapping has no modulo bias.
    function test_the_mapping_has_no_modulo_bias() public {
        VM.skip(true);
    }

    /// @notice Tickets and prizes always balance.
    function test_tickets_and_prizes_always_balance() public {
        VM.skip(true);
    }
}
