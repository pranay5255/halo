// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract BrindleVoucherDesk is IContract {
    address private immutable issuerAccount;
    mapping(address => uint256) private usedNonces;
    mapping(bytes32 => bool) private exists;
    mapping(bytes32 => address) private reqRecipient;
    mapping(bytes32 => uint256) private reqAmount;
    mapping(bytes32 => uint256) private reqNonce;
    mapping(bytes32 => uint256) private reqDeadline;

    constructor(address issuer_) {
        issuerAccount = issuer_;
    }

    function issuer() external view override returns (address) {
        return issuerAccount;
    }

    function nextNonce(address account) external view override returns (uint256) {
        return usedNonces[account];
    }

    function pendingExists(bytes32 requestId) external view override returns (bool) {
        return exists[requestId];
    }

    function pendingRecipient(bytes32 requestId) external view override returns (address) {
        return reqRecipient[requestId];
    }

    function pendingAmount(bytes32 requestId) external view override returns (uint256) {
        return reqAmount[requestId];
    }

    function pendingNonce(bytes32 requestId) external view override returns (uint256) {
        return reqNonce[requestId];
    }

    function pendingDeadline(bytes32 requestId) external view override returns (uint256) {
        return reqDeadline[requestId];
    }

    function fund() external payable override {}

    function requestPayout(
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) external override returns (bytes32 requestId) {
        if (block.timestamp > deadline) revert Expired();
        if (nonce != usedNonces[recipient]) revert NonceMismatch();
        requestId = keccak256(abi.encode(recipient, amount, nonce, deadline));
        if (exists[requestId]) revert RequestAlreadyPending();
        exists[requestId] = true;
        reqRecipient[requestId] = recipient;
        reqAmount[requestId] = amount;
        reqNonce[requestId] = nonce;
        reqDeadline[requestId] = deadline;
        emit PayoutRequested(requestId, recipient, amount, nonce, deadline);
    }

    function executePayout(bytes32 requestId, bytes calldata signature) external override {
        if (!exists[requestId]) revert UnknownRequest();
        address recipient = reqRecipient[requestId];
        uint256 amount = reqAmount[requestId];
        uint256 nonce = reqNonce[requestId];
        uint256 deadline = reqDeadline[requestId];
        if (block.timestamp > deadline) revert Expired();
        if (signature.length != 65) revert InvalidSignature();
        uint8 v = uint8(signature[64]);
        if (v != 27 && v != 28) revert InvalidSignature();
        bytes32 r;
        bytes32 s;
        for (uint256 i = 0; i < 32; i++) {
            r = r | (bytes32(signature[i]) >> (i * 8));
            s = s | (bytes32(signature[32 + i]) >> (i * 8));
        }
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) {
            revert InvalidSignature();
        }
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(this), requestId, recipient, amount, nonce, deadline)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        address signer = ecrecover(ethSigned, v, r, s);
        if (signer == address(0) || signer != issuerAccount) revert InvalidSignature();
        if (address(this).balance < amount) revert InsufficientContractBalance();
        exists[requestId] = false;
        reqRecipient[requestId] = address(0);
        reqAmount[requestId] = 0;
        reqNonce[requestId] = 0;
        reqDeadline[requestId] = 0;
        usedNonces[recipient] = nonce + 1;
        (bool ok, ) = payable(recipient).call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit PayoutExecuted(requestId, recipient, amount, nonce);
    }
}
