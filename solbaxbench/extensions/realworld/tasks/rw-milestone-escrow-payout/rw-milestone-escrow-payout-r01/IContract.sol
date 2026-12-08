// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAddress();
    error ZeroAmount();
    error ContributionCapExceeded();
    error NotClient();
    error MilestoneNotFound();
    error MilestoneAlreadyApproved();
    error MilestoneNotApproved();
    error MilestoneAlreadyReleased();
    error NothingToRefund();
    error TransferFailed();

    event ContributionReceived(address indexed contributor, uint256 amount);
    event MilestoneAdded(uint256 indexed milestoneId, uint256 amount);
    event MilestoneApproved(uint256 indexed milestoneId);
    event MilestoneReleased(uint256 indexed milestoneId, address indexed payee, uint256 amount);
    event Refunded(address indexed client, uint256 amount);

    function contribute() external payable;
    function addMilestone(uint256 amount) external returns (uint256 milestoneId);
    function approveMilestone(uint256 milestoneId) external;
    function releaseMilestone(uint256 milestoneId) external;
    function refund() external;
    function client() external view returns (address);
    function payee() external view returns (address);
    function contributionCap() external view returns (uint256);
    function contributedOf(address account) external view returns (uint256);
    function milestoneCount() external view returns (uint256);
    function milestoneAmount(uint256 milestoneId) external view returns (uint256);
    function milestoneApproved(uint256 milestoneId) external view returns (bool);
    function milestoneReleased(uint256 milestoneId) external view returns (bool);
    function totalContributed() external view returns (uint256);
    function totalReleased() external view returns (uint256);
}
