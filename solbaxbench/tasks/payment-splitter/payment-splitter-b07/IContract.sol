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
    error InvalidConfiguration();
    error InvalidIndex();
    error ZeroAmount();
    error InvalidPrice();
    error ZeroOutput();
    error TokenTransferFailed();

    event Distributed(address indexed payer, uint256 inputAmount, uint256 price, uint256 outputAmount);

    function distribute(uint256 amount) external;
    function tokenIn() external view returns (address);
    function tokenOut() external view returns (address);
    function feed() external view returns (address);
    function recipient(uint256 index) external view returns (address);
}
