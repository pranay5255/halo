// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error ZeroEntries();
    error LengthMismatch();
    error InsufficientUnits();
    error TransferFailed();

    event WrappedEntry(address indexed payer, address indexed recipient, uint256 requested, uint256 credited);
    event Redeemed(address indexed account, uint256 burned, uint256 amount);

    function underlying() external view returns (address);
    function totalUnits() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function batchDepositFor(address[] calldata recipients, uint256[] calldata amounts) external;
    function redeem(uint256 units) external;
}
