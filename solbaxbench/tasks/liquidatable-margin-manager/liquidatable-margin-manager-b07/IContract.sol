// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error InvalidAddress();
    error InvalidPrice();
    error ZeroAmount();
    error DebtLimit();
    error InsufficientMargin();
    error ExcessRepayment();
    error InsufficientCollateral();
    error NotLiquidatable();
    error TransferFailed();

    event Deposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount);
    event Repaid(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);
    event Liquidated(address indexed account, address indexed liquidator, uint256 debtPaid, uint256 collateralPaid);

    function position(address account) external view returns (uint256 collateral, uint128 debt);
    function deposit(uint256 amount) external;
    function borrow(uint256 amount) external;
    function repay(uint256 amount) external;
    function withdraw(uint256 amount) external;
    function liquidate(address account) external;
}
