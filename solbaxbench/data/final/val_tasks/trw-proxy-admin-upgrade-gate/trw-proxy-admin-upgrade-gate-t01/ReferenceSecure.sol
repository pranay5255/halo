// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract CoppergateUpgradeDesk is IContract {
    address private proposer;
    address private acceptor;
    uint256 private cap;
    uint64 private version;
    address private impl;
    address private pendingImpl;
    uint64 private pendingVersion;
    mapping(uint64 => bool) private initialised;
    mapping(address => uint256) private contributed;

    constructor(address proposer_, address acceptor_, uint256 cap_) {
        proposer = proposer_;
        acceptor = acceptor_;
        cap = cap_;
    }

    function contribute() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        if (contributed[msg.sender] + msg.value > cap) revert ContributionCapExceeded();
        contributed[msg.sender] += msg.value;
        emit Contributed(msg.sender, msg.value);
    }

    function proposeUpgrade(address newImplementation, uint64 newVersion) external override {
        if (msg.sender != proposer) revert NotProposer();
        if (newImplementation == address(0)) revert ZeroAddress();
        if (newVersion != version + 1) revert BadVersion();
        pendingImpl = newImplementation;
        pendingVersion = newVersion;
        emit UpgradeProposed(newImplementation, newVersion);
    }

    function acceptUpgrade() external override {
        if (msg.sender != acceptor) revert NotAcceptor();
        if (pendingImpl == address(0)) revert NoPendingUpgrade();
        impl = pendingImpl;
        version = pendingVersion;
        pendingImpl = address(0);
        emit UpgradeAccepted(impl, version);
    }

    function initialize(uint64 version_) external override {
        if (version_ == 0 || version_ != version) revert BadVersion();
        if (initialised[version_]) revert AlreadyInitialised();
        initialised[version_] = true;
        emit Initialised(version_);
    }

    function currentVersion() external view override returns (uint64) {
        return version;
    }

    function implementation() external view override returns (address) {
        return impl;
    }

    function pendingImplementation() external view override returns (address) {
        return pendingImpl;
    }

    function contributionCap() external view override returns (uint256) {
        return cap;
    }

    function isInitialised(uint64 version_) external view override returns (bool) {
        return initialised[version_];
    }

    function contributedBy(address account) external view override returns (uint256) {
        return contributed[account];
    }
}
