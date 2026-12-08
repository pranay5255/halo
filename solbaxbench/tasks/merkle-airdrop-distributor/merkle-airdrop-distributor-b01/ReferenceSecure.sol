// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract TideMerkleCapAirdrop is IContract {
    address private immutable adminAccount;
    address private immutable tokenAddress;
    bytes32 private currentRoot;
    uint256 private accountCap;
    mapping(address => uint256) private claimedAmounts;

    constructor(address token_, bytes32 root_, uint256 cap_) {
        if (token_ == address(0)) revert ZeroAddress();
        if (root_ == bytes32(0)) revert ZeroRoot();
        adminAccount = msg.sender;
        tokenAddress = token_;
        currentRoot = root_;
        accountCap = cap_;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function token() external view override returns (address) {
        return tokenAddress;
    }

    function merkleRoot() external view override returns (bytes32) {
        return currentRoot;
    }

    function perAccountCap() external view override returns (uint256) {
        return accountCap;
    }

    function claimed(address account) external view override returns (uint256) {
        return claimedAmounts[account];
    }

    function setMerkleRoot(bytes32 newRoot) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (newRoot == bytes32(0)) revert ZeroRoot();
        currentRoot = newRoot;
        emit MerkleRootUpdated(newRoot);
    }

    function setPerAccountCap(uint256 newCap) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        accountCap = newCap;
        emit PerAccountCapUpdated(newCap);
    }

    function fund(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!IERC20(tokenAddress).transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        emit Funded(msg.sender, amount);
    }

    function claim(uint256 allocation, uint256 amount, bytes32[] calldata proof) external override {
        if (amount == 0) revert ZeroAmount();
        bytes32 leaf = keccak256(abi.encodePacked(msg.sender, allocation));
        if (!_verify(proof, leaf)) revert InvalidMerkleProof();
        uint256 newTotal = claimedAmounts[msg.sender] + amount;
        if (newTotal > allocation) revert AllocationExceeded();
        if (newTotal > accountCap) revert CapExceeded();
        claimedAmounts[msg.sender] = newTotal;
        if (!IERC20(tokenAddress).transfer(msg.sender, amount)) revert TransferFailed();
        emit Claimed(msg.sender, amount);
    }

    function _verify(bytes32[] calldata proof, bytes32 leaf) private view returns (bool) {
        bytes32 computed = leaf;
        for (uint256 i = 0; i < proof.length; i++) {
            bytes32 node = proof[i];
            if (computed <= node) {
                computed = keccak256(abi.encodePacked(computed, node));
            } else {
                computed = keccak256(abi.encodePacked(node, computed));
            }
        }
        return computed == currentRoot;
    }
}
