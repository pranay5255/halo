// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error InsufficientCollateral();
    error InsufficientLiquidity();
    error DebtOutstanding();
    error TransferFailed();

    event CollateralDeposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount, uint256 fee, uint256 newTier);
    event Repaid(address indexed account, uint256 amount);
    event CollateralExited(address indexed account, uint256 amount);
    event TierAdvanced(address indexed account, uint256 newTier);

    function depositCollateral() external payable;
    function borrow(uint256 amount) external;
    function repay() external payable;
    function exitCollateral(uint256 amount) external;
    function collateralOf(address account) external view returns (uint256);
    function debtOf(address account) external view returns (uint256);
    function lifetimeBorrowedOf(address account) external view returns (uint256);
    function tierOf(address account) external view returns (uint256);
    function feeBpsFor(address account) external view returns (uint256);
    function totalCollateral() external view returns (uint256);
    function availableLiquidity() external view returns (uint256);
}
