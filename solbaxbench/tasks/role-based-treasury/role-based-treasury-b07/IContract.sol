// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IConversionToken {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IConversionFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error InvalidAddress();
    error NotAdmin();
    error NotOfficer();
    error ZeroAmount();
    error InvalidPrice();
    error TokenTransferFailed();

    event OfficerSet(address indexed officer);
    event Converted(address indexed officer, address indexed recipient, uint256 amountIn, uint256 amountOut);

    function admin() external view returns (address);
    function officer() external view returns (address);
    function inputToken() external view returns (address);
    function outputToken() external view returns (address);
    function priceFeed() external view returns (address);
    function setOfficer(address account) external;
    function convert(address recipient, uint256 amountIn) external returns (uint256 amountOut);
}
