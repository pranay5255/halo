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
    error NotEmployee();
    error NotEmployer();
    error NothingToClaim();
    error AlreadyCancelled();
    error TransferFailed();

    event Contributed(address indexed account, uint256 amount);
    event Claimed(address indexed employee, uint256 amount);
    event Cancelled(uint256 vestedPaid, uint256 totalRefunded);
    event Refunded(address indexed account, uint256 amount);

    function contribute(uint256 amount) external;
    function claim() external;
    function cancel() external;
    function vested() external view returns (uint256);
    function contributedOf(address account) external view returns (uint256);
    function totalContributed() external view returns (uint256);
    function paidOut() external view returns (uint256);
    function cap() external view returns (uint256);
    function isCancelled() external view returns (bool);
}
