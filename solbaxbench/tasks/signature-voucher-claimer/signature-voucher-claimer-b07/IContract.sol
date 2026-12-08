// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error NotOfficer();
    error NotRecipient();
    error ZeroAmount();
    error MilestoneAlreadyRecorded();
    error MilestoneNotMet();
    error VoucherAlreadyUsed();
    error VoucherExpired();
    error InvalidSignature();
    error AllocationExceeded();
    error TransferFailed();

    event AllocationFunded(address indexed from, uint256 amount);
    event MilestoneRecorded(uint256 indexed milestoneId, address indexed officer);
    event VoucherClaimed(uint256 indexed voucherId, address indexed recipient, uint256 amount, uint256 milestoneId);

    function token() external view returns (IERC20);
    function issuer() external view returns (address);
    function officer() external view returns (address);
    function allocationCap() external view returns (uint256);
    function totalAllocated() external view returns (uint256);
    function milestoneMet(uint256 milestoneId) external view returns (bool);
    function voucherUsed(uint256 voucherId) external view returns (bool);

    function voucherDigest(
        uint256 voucherId,
        address recipient,
        uint256 amount,
        uint256 milestoneId,
        uint256 deadline
    ) external view returns (bytes32);

    function fundAllocation(uint256 amount) external;
    function recordMilestone(uint256 milestoneId) external;
    function claimVoucher(
        uint256 voucherId,
        address recipient,
        uint256 amount,
        uint256 milestoneId,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;
}
