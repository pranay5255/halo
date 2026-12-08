// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidSchedule();
    error NotBeneficiary();
    error PendingExists();
    error InvalidRequest();
    error InsufficientVested();
    error NoPending();
    error TransferFailed();

    event Requested(address indexed destination, uint256 amount);
    event Cancelled(address indexed destination, uint256 amount);
    event Executed(address indexed destination, uint256 amount);

    function token() external view returns (address);
    function beneficiary() external view returns (address);
    function allocation() external view returns (uint192);
    function start() external view returns (uint64);
    function end() external view returns (uint64);
    function released() external view returns (uint256);
    function pending() external view returns (address destination, uint256 amount);
    function vested() external view returns (uint256);
    function request(address destination, uint256 amount) external;
    function cancel() external;
    function execute() external;
}
