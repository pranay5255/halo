// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error ZeroAddress();
    error ZeroAmount();
    error EmptyMilestoneSet();
    error NotPlanPayer();
    error InvalidMilestone();
    error MilestoneAlreadyReleased();
    error TransferFailed();

    event PlanCreated(
        uint256 indexed planId,
        address indexed payer,
        address indexed worker,
        address token,
        uint256 milestoneCount,
        uint256 totalAmount
    );
    event MilestoneAccepted(uint256 indexed planId, uint256 indexed milestoneId, uint256 amount);
    event BatchPaid(uint256 indexed planId, uint256 count, uint256 totalAmount);

    function createPlan(address token, address worker, uint256[] calldata amounts) external returns (uint256 planId);
    function acceptMilestones(uint256 planId, uint256[] calldata milestoneIds) external;

    function planPayer(uint256 planId) external view returns (address);
    function planWorker(uint256 planId) external view returns (address);
    function planToken(uint256 planId) external view returns (address);
    function milestoneCount(uint256 planId) external view returns (uint256);
    function milestoneAmount(uint256 planId, uint256 milestoneId) external view returns (uint256);
    function milestoneReleased(uint256 planId, uint256 milestoneId) external view returns (bool);
    function escrowedBalance(uint256 planId) external view returns (uint256);
    function nextPlanId() external view returns (uint256);
}
