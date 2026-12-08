// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error InvalidConfiguration();
    error ZeroAmount();
    error InvalidPrice();
    error InvalidBalance();
    error TransferFailed();
    error InsufficientUnits();
    error Busy();

    event Wrapped(address indexed account, uint256 requested, uint256 received, uint256 price, uint256 units);
    event Redeemed(address indexed account, uint256 units);

    function wrap(uint256 amount) external;
    function redeem(uint256 units) external;
    function unitsOf(address account) external view returns (uint256);
    function totalUnits() external view returns (uint256);
}
