// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract MarloweBitmapEscrow is IContract {
    address private immutable operatorRole;
    uint64 private immutable window;
    mapping(address => bool) private allowlist;
    mapping(address => mapping(uint256 => uint256)) private bitmap;

    struct Request {
        address token;
        address approver;
        address recipient;
        uint256 amount;
        uint256 bitIndex;
        uint64 deadline;
        uint256 filledAmount;
        bool cancelled;
    }

    mapping(bytes32 => Request) private requests;

    constructor(address operator_, address[] memory allowedTokens_, uint64 maxWindow_) {
        operatorRole = operator_;
        window = maxWindow_;
        for (uint256 i = 0; i < allowedTokens_.length; i++) {
            allowlist[allowedTokens_[i]] = true;
        }
    }

    function operator() external view override returns (address) {
        return operatorRole;
    }

    function maxWindow() external view override returns (uint64) {
        return window;
    }

    function tokenAllowed(address token) external view override returns (bool) {
        return allowlist[token];
    }

    function isBitSpent(address approver, uint256 bitIndex) external view override returns (bool) {
        return bitmap[approver][bitIndex >> 8] & (1 << (bitIndex & 255)) != 0;
    }

    function getRequest(bytes32 requestId)
        external
        view
        override
        returns (
            address token,
            address approver,
            address recipient,
            uint256 amount,
            uint256 bitIndex,
            uint64 deadline,
            uint256 filledAmount,
            bool cancelled
        )
    {
        Request storage req = requests[requestId];
        return (
            req.token,
            req.approver,
            req.recipient,
            req.amount,
            req.bitIndex,
            req.deadline,
            req.filledAmount,
            req.cancelled
        );
    }

    function request(
        address token,
        address approver,
        address recipient,
        uint256 amount,
        uint256 bitIndex,
        uint64 deadline
    ) external override returns (bytes32 requestId) {
        if (msg.sender != operatorRole) revert NotOperator();
        if (!allowlist[token]) revert TokenNotAllowed();
        if (amount == 0) revert AmountZero();
        if (uint256(deadline) <= block.timestamp) revert DeadlinePassed();
        if (uint256(deadline) > block.timestamp + uint256(window)) revert DeadlineTooLong();
        requestId = keccak256(
            abi.encode(block.chainid, address(this), token, approver, recipient, amount, bitIndex, deadline)
        );
        if (requests[requestId].approver != address(0)) revert DuplicateRequest();
        requests[requestId] = Request(token, approver, recipient, amount, bitIndex, deadline, 0, false);
        emit Requested(requestId, approver, amount);
    }

    function execute(bytes32 requestId, uint8 v, bytes32 r, bytes32 s) external override {
        Request storage req = requests[requestId];
        if (req.approver == address(0)) revert UnknownRequest();
        if (req.cancelled) revert Cancelled();
        if (block.timestamp > req.deadline) revert Expired();
        if (req.filledAmount != 0) revert AlreadySettled();
        uint256 word = bitmap[req.approver][req.bitIndex >> 8];
        uint256 mask = 1 << (req.bitIndex & 255);
        if (word & mask != 0) revert BitSpent();
        if (v != 27 && v != 28) revert InvalidSignature();
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) {
            revert InvalidSignature();
        }
        bytes32 digest = keccak256(
            abi.encodePacked(
                "\x19Ethereum Signed Message:\n32",
                keccak256(abi.encode(address(this), requestId))
            )
        );
        address signer = ecrecover(digest, v, r, s);
        if (signer == address(0) || signer != req.approver) revert InvalidSignature();
        bool ok = IERC20(req.token).transferFrom(req.approver, req.recipient, req.amount);
        if (!ok) revert TransferFailed();
        bitmap[req.approver][req.bitIndex >> 8] = word | mask;
        req.filledAmount = req.amount;
        emit Settled(requestId, req.approver, req.recipient, req.amount);
    }

    function cancel(bytes32 requestId) external override {
        Request storage req = requests[requestId];
        if (req.approver == address(0)) revert UnknownRequest();
        if (msg.sender != req.approver) revert NotApprover();
        if (req.filledAmount != 0) revert AlreadySettled();
        if (req.cancelled) revert Cancelled();
        req.cancelled = true;
        emit RequestCancelled(requestId, req.approver);
    }

    function allowToken(address token) external override {
        if (msg.sender != operatorRole) revert NotOperator();
        allowlist[token] = true;
        emit TokenAllowed(token);
    }
}
