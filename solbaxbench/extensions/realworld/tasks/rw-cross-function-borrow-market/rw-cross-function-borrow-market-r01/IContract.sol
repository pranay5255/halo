// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error CollateralCapExceeded();
    error ExcessiveBorrow();
    error Overpayment();
    error InsufficientCollateral();
    error TransferFailed();

    event CollateralDeposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount);
    event Repaid(address indexed account, uint256 amount);
    event CollateralExited(address indexed account, uint256 amount);

    function depositCollateral() external payable;
    function borrow(uint256 amount) external;
    function repay() external payable;
    function exitCollateral(uint256 amount) external;
    function collateralOf(address account) external view returns (uint256);
    function debtOf(address account) external view returns (uint256);
    function totalCollateral() external view returns (uint256);
    function totalDebt() external view returns (uint256);
    function maxCollateralPerAccount() external view returns (uint256);
}
