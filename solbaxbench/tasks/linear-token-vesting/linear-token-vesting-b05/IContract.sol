// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IContract {
    error ZeroAddress();
    error InvalidSchedule();
    error NotAdmin();
    error NotOperator();
    error NothingDue();
    error TransferFailed();
    event OperatorSet(address indexed operator);
    event Released(address indexed beneficiary, uint256 amount);
    function admin() external view returns (address);
    function operator() external view returns (address);
    function token() external view returns (address);
    function beneficiary() external view returns (address);
    function allocation() external view returns (uint128);
    function start() external view returns (uint64);
    function duration() external view returns (uint64);
    function released() external view returns (uint256);
    function vested() external view returns (uint256);
    function setOperator(address account) external;
    function release() external;
}
