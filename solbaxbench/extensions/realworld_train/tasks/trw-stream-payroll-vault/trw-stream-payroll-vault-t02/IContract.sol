// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 value) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAddress();
    error InvalidSchedule();
    error NotEmployer();
    error NotEmployee();
    error AlreadyFunded();
    error NotFunded();
    error ZeroAmount();
    error FundingFailed();
    error TransferFailed();
    error CliffNotReached();
    error NothingToWithdraw();
    error ExceedsVested();
    error CancellationPending();
    error NoCancellationRequest();
    error CancellationNotReady();
    error AlreadyCancelled();

    event Funded(address indexed employer, uint256 amount);
    event Withdrawn(address indexed employee, uint256 amount, uint256 totalWithdrawn);
    event CancellationRequested(
        address indexed employer,
        uint64 effectiveAt,
        uint64 readyAt,
        uint256 employeeDue,
        uint256 employerDue
    );
    event CancellationExecuted(
        address indexed executor,
        uint256 employeePaid,
        uint256 employerRefunded,
        uint256 totalWithdrawn
    );

    function fund(uint256 amount) external;
    function vested() external view returns (uint256);
    function withdraw(uint256 amount) external;
    function requestCancellation() external;
    function executeCancellation() external;
    function cancellation()
        external
        view
        returns (uint64 effectiveAt, uint64 readyAt, uint256 employeeDue, uint256 employerDue);
    function schedule()
        external
        view
        returns (
            uint256 deposit_,
            uint64 start_,
            uint64 cliff_,
            uint64 term_,
            uint256 withdrawn_,
            bool cancelled_
        );
    function cancellationDelay() external pure returns (uint64);
}
