// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error InvalidSchedule();
    error NotEmployer();
    error NotEmployee();
    error ZeroAmount();
    error AlreadyFunded();
    error NotFunded();
    error AlreadyCancelled();
    error CancelNotRequested();
    error CancelAlreadyRequested();
    error DelayNotPassed();
    error NothingVested();
    error TransferFailed();

    event Funded(address indexed employer, uint256 amount);
    event EmployeePaid(address indexed employee, uint256 amount);
    event CancelRequested(address indexed employer, uint64 executeAfter);
    event Cancelled(uint256 employeeAmount, uint256 employerAmount);

    function fund(uint256 amount) external;
    function withdraw() external;
    function requestCancel() external;
    function executeCancel() external;
    function streamedAmount() external view returns (uint256);
    function withdrawnByEmployee() external view returns (uint256);
    function depositAmount() external view returns (uint256);
    function cancelExecuteAt() external view returns (uint64);
    function isCancelled() external view returns (bool);
}
