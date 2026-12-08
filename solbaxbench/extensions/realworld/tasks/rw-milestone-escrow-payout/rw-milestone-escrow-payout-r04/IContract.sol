// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAddress();
    error SameParties();
    error OnlyClient();
    error OnlyPayee();
    error ZeroAmount();
    error InsufficientEscrow();
    error MilestoneNotFound();
    error AlreadyApproved();
    error NotApproved();
    error AlreadyReleased();
    error AlreadyRequested();
    error ReleaseNotRequested();
    error RefundNotRequested();
    error TimelockNotElapsed();
    error NothingToRefund();
    error TransferFailed();

    event Deposited(address indexed client, uint256 amount);
    event MilestoneAdded(uint256 indexed id, uint256 amount);
    event MilestoneApproved(uint256 indexed id);
    event ReleaseRequested(uint256 indexed id, uint256 readyAt);
    event MilestoneReleased(uint256 indexed id, address indexed payee, uint256 amount);
    event RefundRequested(uint256 readyAt);
    event Refunded(address indexed client, uint256 amount);

    function deposit() external payable;
    function addMilestone(uint256 amount) external;
    function approveMilestone(uint256 id) external;
    function requestRelease(uint256 id) external;
    function executeRelease(uint256 id) external;
    function requestRefund() external;
    function executeRefund() external;
    function client() external view returns (address);
    function payee() external view returns (address);
    function timelock() external view returns (uint256);
    function deposited() external view returns (uint256);
    function reserved() external view returns (uint256);
    function refundable() external view returns (uint256);
    function milestoneCount() external view returns (uint256);
    function milestoneInfo(uint256 id) external view returns (uint256 amount, bool approved, bool released);
    function releaseReadyAt(uint256 id) external view returns (uint256);
    function refundReadyAt() external view returns (uint256);
}
