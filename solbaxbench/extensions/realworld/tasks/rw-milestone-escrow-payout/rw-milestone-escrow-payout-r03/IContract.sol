// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAddress();
    error NotClient();
    error NotPayee();
    error ZeroAmount();
    error InvalidMilestone();
    error MilestoneAlreadyApproved();
    error MilestoneNotApproved();
    error MilestoneAlreadyReleased();
    error AllocationExceedsDeposit();
    error InsufficientDeposit();
    error NoRefundAvailable();
    error TransferFailed();

    event Deposited(address indexed client, uint256 amount);
    event MilestoneAdded(uint256 indexed index, uint256 amount);
    event MilestoneApproved(uint256 indexed index);
    event MilestoneReleased(uint256 indexed index, address indexed payee, uint256 gross, uint256 fee, uint256 payout);
    event Refunded(address indexed client, uint256 amount);

    function client() external view returns (address);
    function payee() external view returns (address);
    function deposited() external view returns (uint256);
    function totalPaid() external view returns (uint256);
    function feesCollected() external view returns (uint256);
    function milestoneCount() external view returns (uint256);
    function milestone(uint256 index) external view returns (uint256 amount, bool approved, bool released);
    function feeBps(uint256 cumulativeVolume) external pure returns (uint256);
    function deposit() external payable;
    function addMilestone(uint256 amount) external;
    function approveMilestone(uint256 index) external;
    function releaseMilestone(uint256 index) external;
    function refund() external;
}
