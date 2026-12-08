// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract FernVoucherQueue is IContract {
    address private immutable tokenAddress;
    address private immutable issuerAddress;
    uint256 private immutable allocationCap;
    uint256 private totalAllocated;
    mapping(address => uint256) private pendingAmounts;
    mapping(address => mapping(uint256 => bool)) private usedNonces;

    constructor(address token_, address issuer_, uint256 cap_) {
        if (token_ == address(0) || issuer_ == address(0)) revert InvalidAddress();
        tokenAddress = token_;
        issuerAddress = issuer_;
        allocationCap = cap_;
    }

    function token() external view override returns (address) { return tokenAddress; }
    function issuer() external view override returns (address) { return issuerAddress; }
    function cap() external view override returns (uint256) { return allocationCap; }
    function allocated() external view override returns (uint256) { return totalAllocated; }
    function pending(address account) external view override returns (uint256) { return pendingAmounts[account]; }
    function used(address account, uint256 nonce) external view override returns (bool) { return usedNonces[account][nonce]; }

    function request(address account, uint256 amount, uint256 nonce, uint256 deadline, uint8 v, bytes32 r, bytes32 s) external override {
        if (account == address(0)) revert InvalidAddress();
        if (amount == 0) revert InvalidAmount();
        if (block.timestamp > deadline) revert Expired();
        if (pendingAmounts[account] != 0) revert PendingExists();
        if (usedNonces[account][nonce]) revert NonceUsed();
        if (amount > allocationCap - totalAllocated) revert CapExceeded();
        if (v != 27 && v != 28) revert InvalidSignature();
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) revert InvalidSignature();
        bytes32 digest = keccak256(abi.encode(block.chainid, address(this), account, amount, nonce, deadline));
        bytes32 signedDigest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        address signer = ecrecover(signedDigest, v, r, s);
        if (signer == address(0) || signer != issuerAddress) revert InvalidSignature();
        usedNonces[account][nonce] = true;
        totalAllocated += amount;
        pendingAmounts[account] = amount;
        emit Requested(account, amount, nonce);
    }

    function execute(address account) external override {
        uint256 amount = pendingAmounts[account];
        if (amount == 0) revert NoPending();
        pendingAmounts[account] = 0;
        if (!IERC20(tokenAddress).transfer(account, amount)) revert TransferFailed();
        emit Executed(account, amount);
    }
}
