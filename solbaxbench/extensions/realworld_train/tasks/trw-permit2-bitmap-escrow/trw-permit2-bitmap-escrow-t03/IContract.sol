// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAddress();
    error ZeroAmount();
    error InvalidThreshold();
    error OnlyGuardian();
    error OnlyApprover();
    error SettlerNotAllowed();
    error SettlementPaused();
    error ApprovalExpired();
    error ApprovalCancelled();
    error ApprovalConsumed();
    error ApprovalTermsChanged();
    error FillExceedsApproval();
    error InsufficientEscrow();
    error InvalidSignature();
    error TransferFailed();

    event Deposited(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);
    event SettlerUpdated(address indexed settler, bool allowed);
    event PauseUpdated(bool paused);
    event CancellationRecorded(address indexed approver, uint256 indexed nonce);
    event Settled(
        address indexed approver,
        address indexed recipient,
        uint256 indexed nonce,
        uint256 fillAmount,
        uint256 fee,
        uint256 filledTotal
    );

    function guardian() external view returns (address);
    function feeRecipient() external view returns (address);
    function volumeThreshold() external view returns (uint256);
    function baseFeeBps() external view returns (uint256);
    function tierFeeBps() external view returns (uint256);
    function isPaused() external view returns (bool);
    function isSettlerAllowed(address account) external view returns (bool);
    function escrowBalance(address account) external view returns (uint256);
    function filledAmount(address approver, uint256 nonce) external view returns (uint256);
    function approvalDeadline(address approver, uint256 nonce) external view returns (uint256);
    function settledVolume(address approver) external view returns (uint256);
    function isApprovalConsumed(address approver, uint256 nonce) external view returns (bool);
    function isApprovalCancelled(address approver, uint256 nonce) external view returns (bool);
    function quoteFee(address approver, uint256 fillAmount) external view returns (uint256);
    function approvalDigest(
        address approver,
        address recipient,
        uint256 approvedAmount,
        uint256 nonce,
        uint256 deadline
    ) external view returns (bytes32);

    function deposit() external payable;
    function withdraw(uint256 amount) external;
    function setSettler(address settler, bool allowed) external;
    function setPaused(bool paused_) external;
    function cancelApproval(address approver, uint256 nonce) external;
    function settle(
        address approver,
        address payable recipient,
        uint256 approvedAmount,
        uint256 fillAmount,
        uint256 nonce,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;
}
