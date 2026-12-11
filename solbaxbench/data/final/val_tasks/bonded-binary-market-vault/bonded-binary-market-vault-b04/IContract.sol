// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAddress();
    error InvalidDuration();
    error NotOpen();
    error NotClosed();
    error AlreadySettled();
    error NotSettled();
    error InvalidOutcome();
    error ZeroAmount();
    error NothingStaked();
    error NoWinningShares();
    error InsufficientShares();
    error NothingPending();
    error TransferFailed();

    event Staked(address indexed account, uint8 indexed outcome, uint256 amount);
    event Settled(uint8 indexed winningOutcome, uint256 winningPool, uint256 losingPool);
    event RedeemRequested(address indexed account, uint256 shares, uint256 payout);
    event RedeemExecuted(address indexed account, uint256 payout);

    function collateral() external view returns (address);
    function closeTime() external view returns (uint256);
    function settled() external view returns (bool);
    function winningOutcome() external view returns (uint8);
    function stakeOf(uint8 outcome, address account) external view returns (uint256);
    function poolOf(uint8 outcome) external view returns (uint256);
    function pendingOf(address account) external view returns (uint256);
    function stake(uint8 outcome, uint256 amount) external;
    function settle() external;
    function requestRedeem(uint256 shares) external;
    function executeRedeem() external;
}
