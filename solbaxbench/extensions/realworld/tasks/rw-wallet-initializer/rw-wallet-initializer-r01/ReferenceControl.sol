// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract CobwebQuorumPurse is IContract {
    bool private initialized;
    address[] private owners;
    mapping(address => bool) private ownerSet;
    uint256 private thresholdValue;
    uint256 private cap;
    mapping(address => uint256) private contributed;
    uint256 private total;

    function initialize(address[] calldata owners_, uint256 threshold_, uint256 perAccountCap_) external override {
        while (owners.length > 0) {
            ownerSet[owners[owners.length - 1]] = false;
            owners.pop();
        }
        if (owners_.length == 0) revert InvalidOwners();
        for (uint256 i = 0; i < owners_.length; i++) {
            address o = owners_[i];
            if (o == address(0)) revert InvalidOwners();
            if (ownerSet[o]) revert InvalidOwners();
            ownerSet[o] = true;
            owners.push(o);
        }
        if (threshold_ == 0 || threshold_ > owners_.length) revert InvalidThreshold();
        if (perAccountCap_ == 0) revert InvalidCap();
        thresholdValue = threshold_;
        cap = perAccountCap_;
        initialized = true;
        emit Initialized(msg.sender, owners_.length, threshold_, perAccountCap_);
    }

    function contribute() external payable override {
        if (!initialized) revert NotInitialized();
        if (msg.value == 0) revert ZeroAmount();
        uint256 next = contributed[msg.sender] + msg.value;
        if (next > cap) revert CapExceeded(next, cap);
        contributed[msg.sender] = next;
        total += msg.value;
        emit Contributed(msg.sender, msg.value, next);
    }

    function release(address payable to, uint256 amount) external override {
        if (!initialized) revert NotInitialized();
        if (!ownerSet[msg.sender]) revert NotOwner();
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (amount > address(this).balance) revert InsufficientBalance();
        (bool ok, ) = to.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Released(to, amount);
    }

    function isInitialized() external view override returns (bool) {
        return initialized;
    }

    function isOwner(address account) external view override returns (bool) {
        return ownerSet[account];
    }

    function getOwners() external view override returns (address[] memory) {
        return owners;
    }

    function threshold() external view override returns (uint256) {
        return thresholdValue;
    }

    function perAccountCap() external view override returns (uint256) {
        return cap;
    }

    function contributedOf(address account) external view override returns (uint256) {
        return contributed[account];
    }

    function totalReceived() external view override returns (uint256) {
        return total;
    }
}
