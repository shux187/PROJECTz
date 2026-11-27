// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @title FairRaffle
/// @notice A raffle that draws its winner with VRF.
/// @dev A skeleton: every function reverts until it's built.
contract FairRaffle {
    /// @notice It isn't built yet.
    error NotBuilt();

    /// @notice Where the raffle stands.
    enum Status {
        Open,
        Drawing,
        Closed
    }

    /// @notice Emitted when someone enters.
    event Entered(address indexed player, uint256 tickets);
    /// @notice Emitted when the winner is drawn.
    event Drawn(address indexed winner, uint256 prize);

    /// @notice Buys tickets.
    function enter(
        uint256 /* tickets */
    )
        external
        payable
    {
        revert NotBuilt();
    }

    /// @notice Asks for randomness, once the raffle is due.
    function draw()
        external
        returns (
            uint256 /* requestId */
        )
    {
        revert NotBuilt();
    }

    /// @notice Takes the randomness from the coordinator, and nobody else.
    function rawFulfillRandomWords(
        uint256,
        /* requestId */
        uint256[] calldata /* words */
    )
        external
    {
        revert NotBuilt();
    }

    /// @notice Pays out what the caller has won.
    function withdraw() external {
        revert NotBuilt();
    }

    /// @notice Maps a random word to a ticket, without bias.
    function pickWinner(
        uint256,
        /* word */
        uint256 /* tickets */
    )
        public
        pure
        returns (uint256)
    {
        revert NotBuilt();
    }
}
