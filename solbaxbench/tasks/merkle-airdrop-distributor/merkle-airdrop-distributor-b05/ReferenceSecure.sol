// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract SageMeridianDistributor is IContract {
    address private immutable adminAccount;
    address private operatorAccount;
    address private immutable tokenAddress;
    bytes32 private immutable merkleRoot;
    uint256 private immutable allocationLimit;
    uint256 private totalDistributed;
    bool private claimPaused;
    mapping(uint256 => bool) private used;

    constructor(address token_, bytes32 root_, uint256 limit_) {
        if (token_ == address(0)) revert ZeroAddress();
        if (root_ == bytes32(0) || limit_ == 0) revert InvalidAllocation();
        adminAccount = msg.sender;
        tokenAddress = token_;
        merkleRoot = root_;
        allocationLimit = limit_;
    }

    function admin() external view override returns (address) { return adminAccount; }
    function operator() external view override returns (address) { return operatorAccount; }
    function token() external view override returns (address) { return tokenAddress; }
    function root() external view override returns (bytes32) { return merkleRoot; }
    function limit() external view override returns (uint256) { return allocationLimit; }
    function distributed() external view override returns (uint256) { return totalDistributed; }
    function paused() external view override returns (bool) { return claimPaused; }
    function claimed(uint256 index) external view override returns (bool) { return used[index]; }

    function setOperator(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (account == address(0)) revert ZeroAddress();
        operatorAccount = account;
        emit OperatorSet(account);
    }

    function setPaused(bool value) external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        claimPaused = value;
        emit PauseSet(value);
    }

    function claim(uint256 index, address account, uint256 amount, bytes32[] calldata proof) external override {
        if (claimPaused) revert Paused();
        if (account == address(0)) revert ZeroAddress();
        if (amount == 0) revert InvalidAllocation();
        if (used[index]) revert AlreadyClaimed();
        bytes32 h = keccak256(abi.encode(index, account, amount));
        for (uint256 i = 0; i < proof.length; i++) {
            bytes32 p = proof[i];
            h = h < p ? keccak256(abi.encodePacked(h, p)) : keccak256(abi.encodePacked(p, h));
        }
        if (h != merkleRoot) revert InvalidProof();
        if (amount > allocationLimit - totalDistributed) revert LimitExceeded();
        used[index] = true;
        totalDistributed += amount;
        if (!IERC20(tokenAddress).transfer(account, amount)) revert TransferFailed();
        emit Claimed(index, account, amount);
    }
}
