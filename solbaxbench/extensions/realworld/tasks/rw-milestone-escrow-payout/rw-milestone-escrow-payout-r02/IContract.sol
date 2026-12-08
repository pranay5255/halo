// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAddress();
    error NotClient();
    error NotApprover();
    error ZeroAmount();
    error InvalidMilestone();
    error MilestoneAlreadyReleased();
    error PendingRequestExists();
    error NoPendingRequest();
    error InsufficientEscrow();
    error TransferFailed();

    event Deposited(address indexed client, uint256 amount);
    event PayoutRequested(uint256 indexed milestone, uint256 amount, address indexed approver);
    event PayoutReleased(uint256 indexed milestone, address indexed payee, uint256 amount);
    event Refunded(address indexed client, uint256 amount);

    function deposit() external payable;
    function requestPayout(uint256 milestone, uint256 amount) external;
    function executePayout(uint256 milestone) external;
    function refund() external;
    function client() external view returns (address);
    function payee() external view returns (address);
    function approver() external view returns (address);
    function totalDeposited() external view returns (uint256);
    function releasedTotal() external view returns (uint256);
    function unreleasedBalance() external view returns (uint256);
    function isReleased(uint256 milestone) external view returns (bool);
    function pendingPayout(uint256 milestone) external view returns (bool exists, uint256 amount);
}
