// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotOwner();
    error NotRecorder();
    error ZeroAmount();
    error MilestoneExists();
    error InvalidBeneficiary();
    error UnknownMilestone();
    error AlreadyMet();
    error MilestoneNotMet();
    error BeneficiaryMismatch();
    error InvalidSignature();
    error NonceAlreadyUsed();
    error ExpiredRequest();
    error InsufficientDeposit();
    error TransferFailed();

    event RecorderUpdated(address indexed recorder);
    event MilestoneFunded(bytes32 indexed milestoneId, address indexed depositor, address indexed beneficiary, uint256 amount);
    event MilestoneMarked(bytes32 indexed milestoneId, address indexed recorder);
    event FundsReleased(bytes32 indexed milestoneId, address indexed beneficiary, uint256 amount, address indexed relayer);

    function owner() external view returns (address);
    function recorder() external view returns (address);
    function setRecorder(address account) external;
    function depositMilestone(bytes32 milestoneId, address beneficiary) external payable;
    function markMilestoneMet(bytes32 milestoneId) external;
    function release(bytes32 milestoneId, address payable beneficiary, uint256 amount, uint256 deadline, uint256 nonce, uint8 v, bytes32 r, bytes32 s) external;
    function depositOf(bytes32 milestoneId) external view returns (address depositor, address beneficiary, uint256 amount, bool met);
    function nonceUsed(address signer, uint256 nonce) external view returns (bool);
}
