// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    enum Phase { Idle, Commit, Reveal, Settled }

    error NotAdmin();
    error NotOperator();
    error WrongPhase(Phase expected, Phase actual);
    error AlreadySettled();
    error NoRevealedEntries();
    error CapReached();
    error AlreadyCommitted();
    error DuplicateCommitment();
    error UnknownCommitment();
    error AlreadyRevealed();
    error BadReveal();
    error IncorrectFee();
    error NotWinner();
    error ZeroFee();
    error NothingToClaim();
    error TransferFailed();

    event OperatorGranted(address indexed account);
    event OperatorRevoked(address indexed account);
    event EntryFeeSet(uint256 fee);
    event PhaseOpened(Phase phase);
    event Committed(address indexed entrant, bytes32 commitment);
    event Revealed(address indexed entrant, bytes32 secret);
    event Settled(address indexed winner, uint256 prize);
    event PrizePaid(address indexed winner, uint256 prize);
    event PrizeHeld(address indexed winner, uint256 prize);
    event PrizeClaimed(address indexed winner, uint256 prize);

    function admin() external view returns (address);
    function isOperator(address account) external view returns (bool);
    function phase() external view returns (Phase);
    function entryFee() external view returns (uint256);
    function maxEntries() external view returns (uint256);
    function entryCount() external view returns (uint256);
    function revealedCount() external view returns (uint256);
    function commitmentOf(address entrant) external view returns (bytes32);
    function winner() external view returns (address);
    function prizePool() external view returns (uint256);
    function pendingWithdrawals(address account) external view returns (uint256);

    function grantOperator(address account) external;
    function revokeOperator(address account) external;
    function setEntryFee(uint256 newFee) external;
    function openCommit() external;
    function commit(bytes32 commitment) external payable;
    function openReveal() external;
    function reveal(bytes32 secret, bytes32 salt) external;
    function settle() external;
    function claimPrize() external;
}
