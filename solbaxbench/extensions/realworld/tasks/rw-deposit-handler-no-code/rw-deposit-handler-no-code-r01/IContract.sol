// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error CapExceeded();
    error NoTokenCode();
    error TransferFailed();

    event Deposited(address indexed account, uint256 amount);

    function deposit(uint256 amount) external;
    function balanceOf(address account) external view returns (uint256);
    function totalDeposited() external view returns (uint256);
    function depositToken() external view returns (address);
    function perAccountCap() external view returns (uint256);
}
