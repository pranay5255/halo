// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidConfig();
    error InvalidAmount();
    error Pending();
    error CapExceeded();
    error NoRequest();
    error WrongPayment();
    error TransferFailed();

    event Requested(address indexed buyer, uint256 amount, uint256 quote);
    event Cancelled(address indexed buyer, uint256 amount);
    event Executed(address indexed buyer, uint256 amount, uint256 quote);

    function request(uint256 amount) external;
    function cancel() external;
    function execute() external payable;
    function requestOf(address account) external view returns (uint256 amount, uint256 quote);
    function totals() external view returns (uint256 sold, uint256 reserved);
    function config() external view returns (address token, address recipient, uint256 cap, uint256 numerator, uint256 denominator);
}
