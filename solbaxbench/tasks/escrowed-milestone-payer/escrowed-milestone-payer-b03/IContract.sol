// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error ZeroAddress();
    error EmptyMilestones();
    error ZeroAmount();
    error EscrowNotFound();
    error NotClient();
    error EscrowFullyReleased();
    error InsufficientFundedBalance();
    error MilestoneOutOfRange();
    error TransferFailed();

    event EscrowOpened(
        uint256 indexed escrowId,
        address indexed client,
        address indexed payee,
        address token,
        uint256 totalAmount,
        uint256 milestoneCount
    );
    event EscrowFunded(uint256 indexed escrowId, address indexed funder, uint256 amount, uint256 totalFunded);
    event MilestoneApproved(
        uint256 indexed escrowId,
        uint256 indexed milestoneIndex,
        uint256 grossAmount,
        uint256 feeAmount,
        uint256 netAmount,
        uint256 feeBps
    );

    function openEscrow(address payee, address token, uint256[] calldata milestoneAmounts) external returns (uint256 escrowId);
    function fundEscrow(uint256 escrowId, uint256 amount) external;
    function approveNextMilestone(uint256 escrowId) external;
    function escrowCount() external view returns (uint256);
    function getEscrow(uint256 escrowId)
        external
        view
        returns (
            address client,
            address payee,
            address token,
            uint256 milestoneCount,
            uint256 nextMilestoneIndex,
            uint256 totalAmount,
            uint256 totalFunded,
            uint256 totalReleased
        );
    function milestoneAmount(uint256 escrowId, uint256 index) external view returns (uint256);
    function currentFeeBps(uint256 escrowId) external view returns (uint256);
}
