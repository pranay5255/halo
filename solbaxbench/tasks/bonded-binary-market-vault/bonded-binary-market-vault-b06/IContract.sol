// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error NotAdmin();
    error NotOperator();
    error ZeroAddress();
    error ZeroAmount();
    error AlreadySettled();
    error NotSettled();
    error NotWinningOutcome();
    error InsufficientShares();
    error LengthMismatch();
    error TransferFailed();

    event OperatorUpdated(address indexed operator);
    event Deposited(address indexed account, uint256 amount);
    event Settled(bool indexed winningOutcome);
    event Redeemed(address indexed account, bool outcome, uint256 shares, uint256 payout);
    event BatchRedeemed(uint256 entries, uint256 totalPayout);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function collateralToken() external view returns (IERC20);
    function settled() external view returns (bool);
    function winningOutcome() external view returns (bool);
    function totalCollateral() external view returns (uint256);
    function yesShares(address account) external view returns (uint256);
    function noShares(address account) external view returns (uint256);
    function setOperator(address account) external;
    function deposit(uint256 amount) external;
    function settle(bool outcome) external;
    function redeem(bool outcome, uint256 shares) external;
    function redeemBatch(address[] calldata accounts, bool[] calldata outcomes, uint256[] calldata shares) external;
}
