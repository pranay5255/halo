// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidSchedule();
    error NotBeneficiary();
    error PendingRequest();
    error NothingAvailable();
    error NoRequest();
    error TransferFailed();

    event Requested(address indexed beneficiary, uint256 amount);
    event Executed(address indexed beneficiary, uint256 amount);

    function schedule() external view returns (address token, address beneficiary, uint128 allocation, uint64 start, uint64 duration);
    function vested() external view returns (uint256);
    function paid() external view returns (uint256);
    function pending() external view returns (uint256);
    function request() external;
    function execute() external;
}
