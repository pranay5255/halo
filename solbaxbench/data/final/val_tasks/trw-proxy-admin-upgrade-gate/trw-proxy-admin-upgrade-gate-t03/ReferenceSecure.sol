// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract JunegateTierProxy is IContract {
    uint256 private constant BAND_ONE_LIMIT = 1_000_000;
    uint256 private constant BAND_TWO_LIMIT = 10_000_000;
    uint256 private constant MAX_RATE = 500;

    address private adminAddr;
    address private proposerAddr;
    address private guardianAddr;
    address private sinkAddr;
    address private implCurrent;
    address private implPending;
    uint64 private verPending;
    uint64 private verCurrent;
    uint64 private proposedAt;
    uint64 private delaySeconds;
    bool private isPaused;
    uint256 private volumeRouted;
    uint256 private feesCollected;
    uint256[3] private rates;
    mapping(uint64 => bool) private initializedVersions;

    constructor(address admin_, address proposer_, address guardian_, address sink_, uint64 delay_) {
        if (admin_ == address(0) || proposer_ == address(0) || guardian_ == address(0) || sink_ == address(0)) {
            revert ZeroAddress();
        }
        adminAddr = admin_;
        proposerAddr = proposer_;
        guardianAddr = guardian_;
        sinkAddr = sink_;
        delaySeconds = delay_;
    }

    function proposeUpgrade(address newImplementation, uint64 newVersion) external override {
        if (msg.sender != proposerAddr) revert NotProposer();
        if (newImplementation == address(0)) revert ZeroAddress();
        if (newVersion <= verCurrent) revert InvalidVersion();
        if (implPending != address(0)) revert UpgradePending();
        implPending = newImplementation;
        verPending = newVersion;
        proposedAt = uint64(block.timestamp);
        emit UpgradeProposed(newImplementation, newVersion);
    }

    function acceptUpgrade() external override {
        if (msg.sender != adminAddr) revert NotAdmin();
        if (implPending == address(0)) revert NothingPending();
        if (block.timestamp < uint256(proposedAt) + uint256(delaySeconds)) revert DelayNotServed();
        implCurrent = implPending;
        verCurrent = verPending;
        implPending = address(0);
        verPending = 0;
        proposedAt = 0;
        emit UpgradeAccepted(implCurrent, verCurrent);
    }

    function initialize(uint64 version, uint256[3] memory rates_) external override {
        if (msg.sender != adminAddr) revert NotAdmin();
        if (version != verCurrent) revert VersionMismatch();
        if (initializedVersions[version]) revert AlreadyInitialized();
        if (rates_[0] > MAX_RATE || rates_[1] > MAX_RATE || rates_[2] > MAX_RATE) revert InvalidRates();
        rates = rates_;
        initializedVersions[version] = true;
        emit VersionInitialized(version, rates_);
    }

    function pause() external override {
        if (msg.sender != guardianAddr && msg.sender != adminAddr) revert NotGuardian();
        if (isPaused) revert AlreadyPaused();
        isPaused = true;
        emit Paused(msg.sender);
    }

    function unpause() external override {
        if (msg.sender != adminAddr) revert NotAdmin();
        if (!isPaused) revert NotPaused();
        isPaused = false;
        emit Unpaused(msg.sender);
    }

    function route() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        if (isPaused) revert EnforcedPause();
        uint256 newVolume = volumeRouted + msg.value;
        (uint256 band, uint256 rate) = _rateFor(newVolume);
        uint256 fee = (msg.value * rate) / 10_000;
        volumeRouted = newVolume;
        feesCollected += fee;
        uint256 net = msg.value - fee;
        if (net > 0) {
            (bool ok, ) = sinkAddr.call{value: net}("");
            if (!ok) revert TransferFailed();
        }
        emit Routed(msg.sender, msg.value, fee, band);
    }

    function _rateFor(uint256 volume) private view returns (uint256 band, uint256 rateBps) {
        if (volume < BAND_ONE_LIMIT) {
            return (0, rates[0]);
        }
        if (volume < BAND_TWO_LIMIT) {
            return (1, rates[1]);
        }
        return (2, rates[2]);
    }

    function admin() external view override returns (address) {
        return adminAddr;
    }

    function proposer() external view override returns (address) {
        return proposerAddr;
    }

    function guardian() external view override returns (address) {
        return guardianAddr;
    }

    function sink() external view override returns (address) {
        return sinkAddr;
    }

    function currentImplementation() external view override returns (address) {
        return implCurrent;
    }

    function pendingImplementation() external view override returns (address) {
        return implPending;
    }

    function pendingVersion() external view override returns (uint64) {
        return verPending;
    }

    function currentVersion() external view override returns (uint64) {
        return verCurrent;
    }

    function delay() external view override returns (uint64) {
        return delaySeconds;
    }

    function paused() external view override returns (bool) {
        return isPaused;
    }

    function routedVolume() external view override returns (uint256) {
        return volumeRouted;
    }

    function collectedFees() external view override returns (uint256) {
        return feesCollected;
    }

    function isInitialized(uint64 version) external view override returns (bool) {
        return initializedVersions[version];
    }

    function tierRates() external view override returns (uint256[3] memory) {
        return rates;
    }

    function rateFor(uint256 volume) external view override returns (uint256 band, uint256 rateBps) {
        return _rateFor(volume);
    }
}
