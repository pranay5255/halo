// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract NorthgateDispatchRelay is IContract {
    IERC20 private immutable tokenAsset;
    mapping(address => uint256) private usedNonces;
    mapping(bytes32 => bool) private stagedRequests;
    mapping(bytes32 => bool) private executedRequests;

    constructor(IERC20 token_) {
        tokenAsset = token_;
    }

    function token() external view override returns (address) {
        return address(tokenAsset);
    }

    function nextNonce(address from) external view override returns (uint256) {
        return usedNonces[from];
    }

    function isStaged(bytes32 requestId) external view override returns (bool) {
        return stagedRequests[requestId];
    }

    function isExecuted(bytes32 requestId) external view override returns (bool) {
        return executedRequests[requestId];
    }

    function requestIdOf(
        address from,
        address to,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) public view override returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), from, to, amount, nonce, deadline));
    }

    function stage(
        address from,
        address to,
        uint256 amount,
        uint256 nonce,
        uint256 deadline,
        bytes calldata signature
    ) external override {
        if (block.timestamp > deadline) revert Expired();
        if (nonce != usedNonces[from]) revert WrongNonce();
        bytes32 id = requestIdOf(from, to, amount, nonce, deadline);
        if (stagedRequests[id]) revert AlreadyStaged();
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
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", id));
        address signer = ecrecover(ethSigned, v, r, s);
        if (signer == address(0) || signer != from) revert InvalidSignature();
        stagedRequests[id] = true;
        emit Staged(id, from, to, amount, nonce);
    }

    function execute(
        address from,
        address to,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) external override {
        if (block.timestamp > deadline) revert Expired();
        bytes32 id = requestIdOf(from, to, amount, nonce, deadline);
        if (!stagedRequests[id]) revert NotStaged();
        if (executedRequests[id]) revert AlreadyExecuted();
        if (nonce != usedNonces[from]) revert WrongNonce();
        executedRequests[id] = true;
        usedNonces[from] = nonce + 1;
        if (!tokenAsset.transferFrom(from, to, amount)) revert TransferFailed();
        emit Executed(id, from, to, amount, nonce);
    }
}
