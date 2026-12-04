// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Test} from "forge-std/Test.sol";
import {FairRaffle} from "../src/FairRaffle.sol";
import {MockCoordinator} from "../src/MockCoordinator.sol";

/// @notice Statistical tests that draws are fair, with Pearson's chi-squared test of goodness of fit.
/// Each test takes many words from a fixed seed, so it's reproducible, counts how often each ticket
/// or player is picked, and compares the statistic with its critical value for a significance of
/// 0.001: a fair mapping passes nine hundred and ninety-nine times in a thousand.
contract StatisticsTest is Test {
    uint256 internal constant WORDS = 10_000;

    FairRaffle internal raffle;
    MockCoordinator internal coordinator;

    function setUp() public {
        coordinator = new MockCoordinator();
        raffle = new FairRaffle(coordinator, bytes32(0), 1, 3, 1_000_000, 1 wei, 1 hours, 1 days, 1_000);
    }

    /// @notice The chi-squared critical value at a significance of 0.001, times 1,000, for the
    /// degrees of freedom the tests use, from the standard tables.
    function critical(uint256 df) internal pure returns (uint256) {
        if (df == 1) return 10_828;
        if (df == 2) return 13_816;
        if (df == 3) return 16_266;
        if (df == 6) return 22_458;
        if (df == 9) return 27_877;
        if (df == 99) return 148_230;
        revert("no critical value for those degrees of freedom");
    }

    /// @notice Pearson's statistic, times 1,000, for counts that should each be total / k:
    /// sum(c**2) * k / total - total, which equals sum((c - E)**2 / E) exactly.
    function chiSquared(uint256[] memory counts, uint256 total) internal pure returns (uint256) {
        uint256 k = counts.length;
        uint256 sumSquares = 0;
        for (uint256 i = 0; i < k; i++) {
            sumSquares += counts[i] * counts[i];
        }
        return sumSquares * k * 1000 / total - total * 1000;
    }

    function word(uint256 seed, uint256 i) internal pure returns (uint256) {
        return uint256(keccak256(abi.encode(seed, i)));
    }

    function test_draws_over_ten_thousand_words_are_uniform_by_chi_squared() public view {
        uint256[6] memory sizes = [uint256(2), 3, 4, 7, 10, 100];
        for (uint256 s = 0; s < sizes.length; s++) {
            uint256 tickets = sizes[s];
            for (uint256 seed = 1; seed <= 3; seed++) {
                uint256[] memory counts = new uint256[](tickets);
                for (uint256 i = 0; i < WORDS; i++) {
                    counts[raffle.pickWinner(word(seed, i), tickets)] += 1;
                }
                uint256 statistic = chiSquared(counts, WORDS);
                assertLt(statistic, critical(tickets - 1), string.concat("tickets: ", vm.toString(tickets)));
            }
        }
    }

    /// @notice The test itself can fail: it rejects a mapping that moves one word in fifty from one
    /// ticket to another, a statistic of about 80 against the critical 27.9.
    function test_the_chi_squared_test_rejects_a_biased_mapping() public pure {
        uint256 tickets = 10;
        uint256[] memory counts = new uint256[](tickets);
        for (uint256 i = 0; i < WORDS; i++) {
            uint256 w = word(1, i);
            // Words leaving 1 modulo 50, a fifth of ticket 1's, go to ticket 0.
            counts[w % 50 == 1 ? 0 : w % tickets] += 1;
        }
        assertGt(chiSquared(counts, WORDS), critical(tickets - 1));
    }

    /// @notice Whole rounds through the raffle: four players, each with one ticket bought in turn,
    /// each round drawn with a word from the seed. Each player should win a quarter of the rounds.
    function test_winners_over_a_thousand_rounds_are_uniform_by_chi_squared() public {
        address[4] memory players = [makeAddr("a"), makeAddr("b"), makeAddr("c"), makeAddr("d")];
        uint256 rounds = 1_000;
        for (uint256 p = 0; p < 4; p++) {
            vm.deal(players[p], 1 ether);
        }
        for (uint256 r = 0; r < rounds; r++) {
            for (uint256 p = 0; p < 4; p++) {
                // Each round, a different player buys first, so no ticket number favours anyone.
                vm.prank(players[(p + r) % 4]);
                raffle.enter{value: 1 wei}(1);
            }
            vm.warp(raffle.roundEnds());
            coordinator.fulfill(raffle.draw(), word(7, r));
        }
        uint256[] memory wins = new uint256[](4);
        for (uint256 p = 0; p < 4; p++) {
            // The prize is the pot, 4 wei a round.
            wins[p] = raffle.prizes(players[p]) / 4;
        }
        assertEq(wins[0] + wins[1] + wins[2] + wins[3], rounds);
        assertLt(chiSquared(wins, rounds), critical(3));
    }
}
