// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IPriceFeed {
    function latestPrice() external view returns (int256 price, uint256 updatedAt);
}

interface IContract {
    error ZeroAmount();
    error InsufficientCollateral();
    error ExcessiveRepayment();
    error StalePrice();
    error InvalidPrice();
    error TransferFailed();
    event Deposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount);
    event Repaid(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);
    function collateralToken() external view returns (address);
    function priceFeed() external view returns (address);
    function maxPriceAge() external view returns (uint256);
    function collateralOf(address account) external view returns (uint256);
    function debtOf(address account) external view returns (uint256);
    function deposit(uint256 amount) external;
    function borrow(uint256 amount) external;
    function repay(uint256 amount) external;
    function withdrawCollateral(uint256 amount) external;
}
