// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract PloverBitmapEscrow is IContract {
    uint256 private constant ACCOUNT_CAP = 100 ether;
    uint256 private constant HALF_CURVE_ORDER =
        0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;

    IERC20 private immutable escrowToken;
    mapping(address => uint256) private escrowed;
    mapping(address => uint256) private approvalWords;

    constructor(address token) {
        if (token == address(0)) revert ZeroToken();
        escrowToken = IERC20(token);
    }

    function token() external view override returns (address) {
        return address(escrowToken);
    }

    function accountCap() external pure override returns (uint256) {
        return ACCOUNT_CAP;
    }

    function contributed(address account) external view override returns (uint256) {
        return escrowed[account];
    }

    function isApprovalUsed(address approver, uint256 nonce) external view override returns (bool) {
        if (nonce >= 256) revert InvalidNonce();
        uint256 mask = uint256(1) << nonce;
        return (approvalWords[approver] & mask) != 0;
    }

    function approvalDigest(
        address approver,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint64 deadline
    ) external view override returns (bytes32) {
        return _approvalDigest(approver, recipient, amount, nonce, deadline);
    }

    function contribute(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 current = escrowed[msg.sender];
        if (amount > ACCOUNT_CAP - current) revert CapExceeded();
        uint256 newTotal = current + amount;
        escrowed[msg.sender] = newTotal;
        if (!escrowToken.transferFrom(msg.sender, address(this), amount)) {
            revert TokenTransferFailed();
        }
        emit Contributed(msg.sender, amount, newTotal);
    }

    function settle(
        address approver,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint64 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external override {
        if (amount == 0) revert ZeroAmount();
        if (nonce >= 256) revert InvalidNonce();
        if (block.timestamp > deadline) revert Expired();
        if (recipient == address(0)) revert ZeroRecipient();
        uint256 mask = uint256(1) << nonce;
        if ((approvalWords[approver] & mask) != 0) revert ApprovalUsed();
        _verifyApproval(approver, recipient, amount, nonce, deadline, v, r, s);
        uint256 balance = escrowed[approver];
        if (amount > balance) revert InsufficientContribution();
        escrowed[approver] = balance - amount;
        approvalWords[approver] |= mask;
        if (!escrowToken.transfer(recipient, amount)) revert TokenTransferFailed();
        emit Settled(approver, recipient, amount, nonce);
    }

    function cancelApproval(uint256 nonce) external override {
        if (nonce >= 256) revert InvalidNonce();
        uint256 mask = uint256(1) << nonce;
        if ((approvalWords[msg.sender] & mask) != 0) revert ApprovalUsed();
        approvalWords[msg.sender] |= mask;
        emit ApprovalCancelled(msg.sender, nonce);
    }

    function _approvalDigest(
        address approver,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint64 deadline
    ) private view returns (bytes32) {
        bytes32 encoded = keccak256(
            abi.encode(block.chainid, address(this), approver, recipient, amount, nonce, deadline)
        );
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", encoded));
    }

    function _verifyApproval(
        address approver,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint64 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) private view {
        if (v != 27 && v != 28) revert InvalidSignature();
        if (uint256(s) > HALF_CURVE_ORDER) revert InvalidSignature();
        bytes32 digest = _approvalDigest(approver, recipient, amount, nonce, deadline);
        address signer = ecrecover(digest, v, r, s);
        if (signer == address(0) || signer != approver) revert InvalidSignature();
    }
}
