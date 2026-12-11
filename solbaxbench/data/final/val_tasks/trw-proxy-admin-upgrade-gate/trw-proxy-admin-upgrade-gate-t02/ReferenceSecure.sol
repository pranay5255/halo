// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract FerngateVersionedProxy is IContract {
    address private immutable _admin;
    uint64 private immutable _upgradeDelay;
    address private _proposer;
    address private _pendingImplementation;
    address private _pendingProposer;
    uint64 private _pendingDeadline;
    address private _currentImplementation;
    uint256 private _acceptedVersion;
    uint256 private _initialisedVersion;
    bool private _paused;
    uint256[2] private _volumeTiers;
    uint256[3] private _ratesBps;

    constructor(address admin_, address proposer_, uint64 upgradeDelay_) {
        if (admin_ == address(0) || proposer_ == address(0)) revert ZeroAddress();
        _admin = admin_;
        _proposer = proposer_;
        _upgradeDelay = upgradeDelay_;
        _initialisedVersion = type(uint256).max;
    }

    function proposeUpgrade(address newImplementation) external override {
        if (msg.sender != _proposer) revert NotProposer();
        if (_paused) revert ContractPaused();
        if (newImplementation == address(0)) revert ZeroAddress();
        if (_pendingImplementation != address(0) && block.timestamp <= _pendingDeadline) revert UpgradePending();
        _pendingImplementation = newImplementation;
        _pendingProposer = msg.sender;
        _pendingDeadline = uint64(block.timestamp) + _upgradeDelay;
        emit UpgradeProposed(msg.sender, newImplementation, _pendingDeadline);
    }

    function acceptUpgrade() external override {
        if (_pendingImplementation == address(0)) revert NoPendingUpgrade();
        if (block.timestamp > _pendingDeadline) revert UpgradeExpired();
        if (_paused) revert ContractPaused();
        if (msg.sender != _pendingProposer && msg.sender != _admin) revert NotAuthorized();
        _currentImplementation = _pendingImplementation;
        _acceptedVersion += 1;
        delete _pendingImplementation;
        delete _pendingProposer;
        delete _pendingDeadline;
        emit UpgradeAccepted(_currentImplementation, _acceptedVersion);
    }

    function cancelPending() external override {
        if (msg.sender != _admin) revert NotAdmin();
        if (_pendingImplementation == address(0)) revert NoPendingUpgrade();
        address implementation = _pendingImplementation;
        delete _pendingImplementation;
        delete _pendingProposer;
        delete _pendingDeadline;
        emit PendingCancelled(implementation);
    }

    function initialize(uint256 version, uint256[2] calldata volumeTiers, uint256[3] calldata ratesBps) external override {
        if (msg.sender != _admin) revert NotAdmin();
        if (version != _acceptedVersion) revert VersionMismatch();
        if (version == _initialisedVersion) revert AlreadyInitialised();
        if (volumeTiers[0] >= volumeTiers[1]) revert InvalidSchedule();
        for (uint256 i = 0; i < 3; ++i) {
            if (ratesBps[i] > 10000) revert InvalidSchedule();
        }
        _volumeTiers = volumeTiers;
        _ratesBps = ratesBps;
        _initialisedVersion = version;
        emit VersionInitialised(version);
    }

    function feeFor(uint256 volume) external view override returns (uint256) {
        if (_initialisedVersion == type(uint256).max) revert NotInitialised();
        uint256 rate = _ratesBps[2];
        if (volume <= _volumeTiers[0]) {
            rate = _ratesBps[0];
        } else if (volume <= _volumeTiers[1]) {
            rate = _ratesBps[1];
        }
        return (volume * rate) / 10000;
    }

    function setPaused(bool paused) external override {
        if (msg.sender != _admin) revert NotAdmin();
        _paused = paused;
        emit PauseChanged(paused);
    }

    function admin() external view override returns (address) {
        return _admin;
    }

    function proposer() external view override returns (address) {
        return _proposer;
    }

    function pendingImplementation() external view override returns (address) {
        return _pendingImplementation;
    }

    function pendingDeadline() external view override returns (uint64) {
        return _pendingDeadline;
    }

    function currentImplementation() external view override returns (address) {
        return _currentImplementation;
    }

    function acceptedVersion() external view override returns (uint256) {
        return _acceptedVersion;
    }

    function initialisedVersion() external view override returns (uint256) {
        return _initialisedVersion;
    }

    function upgradeDelay() external view override returns (uint64) {
        return _upgradeDelay;
    }

    function paused() external view override returns (bool) {
        return _paused;
    }
}
