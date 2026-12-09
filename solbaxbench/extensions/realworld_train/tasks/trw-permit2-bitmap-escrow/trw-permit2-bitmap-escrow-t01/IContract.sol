// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address recipient, uint256 amount) external returns (bool);
    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroToken();
    error ZeroAmount();
    error ZeroRecipient();
    error CapExceeded();
    error InvalidNonce();
    error Expired();
    error ApprovalUsed();
    error InvalidSignature();
    error InsufficientContribution();
    error TokenTransferFailed();

    event Contributed(address indexed account, uint256 amount, uint256 newTotal);
    event Settled(address indexed approver, address indexed recipient, uint256 amount, uint256 nonce);
    event ApprovalCancelled(address indexed approver, uint256 nonce);

    function token() external view returns (address);
    function accountCap() external pure returns (uint256);
    function contributed(address account) external view returns (uint256);
    function isApprovalUsed(address approver, uint256 nonce) external view returns (bool);
    function approvalDigest(
        address approver,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint64 deadline
    ) external view returns (bytes32);
    function contribute(uint256 amount) external;
    function settle(
        address approver,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint64 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;
    function cancelApproval(uint256 nonce) external;
}
