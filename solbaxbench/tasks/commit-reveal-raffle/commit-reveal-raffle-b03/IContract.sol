// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error EntryClosed();
    error RevealNotOpen();
    error RevealClosed();
    error ZeroCommitment();
    error AlreadyCommitted();
    error NothingToReveal();
    error AlreadyRevealed();
    error InvalidReveal();
    error RevealPhaseNotEnded();
    error AlreadySettled();
    error NoWinner();
    error NoPrize();
    error TransferFailed();

    event Committed(address indexed entrant, bytes32 commitment);
    event Revealed(address indexed entrant, bytes32 secret);
    event Settled(address indexed winner, uint256 prize);
    event PrizeClaimed(address indexed winner, uint256 amount);

    function commit(bytes32 commitment) external;
    function reveal(bytes32 secret) external;
    function settle() external;
    function claimPrize() external;
    function commitmentOf(address entrant) external view returns (bytes32);
    function revealedOf(address entrant) external view returns (bool);
    function combinedSeed() external view returns (bytes32);
    function winner() external view returns (address);
    function prizeOf(address account) external view returns (uint256);
    function revealedCount() external view returns (uint256);
    function commitDeadline() external view returns (uint256);
    function revealDeadline() external view returns (uint256);
    function settled() external view returns (bool);
}
