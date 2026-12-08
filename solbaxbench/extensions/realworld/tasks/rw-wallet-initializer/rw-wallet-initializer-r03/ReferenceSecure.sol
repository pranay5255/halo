// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract ThistledownTierWallet is IContract {
    mapping(address => bool) private ownerMap;
    address[] private owners;
    uint256 private thresholdValue;
    uint256[] private volumeThresholds;
    uint256[] private feeBps;
    uint256 private totalVolumeValue;
    bool private initialized;

    constructor() {}

    function initialize(
        address[] calldata owners_,
        uint256 threshold_,
        uint256[] calldata volumeThresholds_,
        uint256[] calldata feeBps_
    ) external override {
        if (initialized) revert AlreadyInitialized();
        _validate(owners_, threshold_, volumeThresholds_, feeBps_);
        for (uint256 i = 0; i < owners.length; ++i) {
            ownerMap[owners[i]] = false;
        }
        delete owners;
        for (uint256 i = 0; i < owners_.length; ++i) {
            ownerMap[owners_[i]] = true;
            owners.push(owners_[i]);
        }
        thresholdValue = threshold_;
        delete volumeThresholds;
        delete feeBps;
        for (uint256 i = 0; i < volumeThresholds_.length; ++i) {
            volumeThresholds.push(volumeThresholds_[i]);
            feeBps.push(feeBps_[i]);
        }
        initialized = true;
        emit Initialized(msg.sender, owners_.length, threshold_);
    }

    function fund() external payable override {
        emit Funded(msg.sender, msg.value);
    }

    function execute(address to, uint256 value, bytes calldata data) external override {
        if (!ownerMap[msg.sender]) revert NotOwner();
        if (to == address(0)) revert ZeroAddress();
        if (value > address(this).balance) revert InsufficientBalance();
        totalVolumeValue += value;
        (bool ok, ) = to.call{value: value}(data);
        if (!ok) revert TransferFailed();
        emit Executed(msg.sender, to, value, totalVolumeValue);
    }

    function isOwner(address account) external view override returns (bool) {
        return ownerMap[account];
    }

    function ownerCount() external view override returns (uint256) {
        return owners.length;
    }

    function threshold() external view override returns (uint256) {
        return thresholdValue;
    }

    function getOwners() external view override returns (address[] memory) {
        return owners;
    }

    function totalVolume() external view override returns (uint256) {
        return totalVolumeValue;
    }

    function feeBpsForVolume(uint256 volume) external view override returns (uint256) {
        return _feeBpsForVolume(volume);
    }

    function quoteFee(uint256 amount) external view override returns (uint256) {
        uint256 rate = _feeBpsForVolume(totalVolumeValue + amount);
        return (amount * rate) / 10000;
    }

    function _feeBpsForVolume(uint256 volume) private view returns (uint256) {
        uint256 len = volumeThresholds.length;
        uint256 rate = feeBps[0];
        for (uint256 i = len; i > 0; --i) {
            if (volume >= volumeThresholds[i - 1]) {
                rate = feeBps[i - 1];
                break;
            }
        }
        return rate;
    }

    function _validate(
        address[] calldata owners_,
        uint256 threshold_,
        uint256[] calldata volumeThresholds_,
        uint256[] calldata feeBps_
    ) private view {
        if (owners_.length == 0) revert EmptyOwners();
        if (threshold_ == 0 || threshold_ > owners_.length) revert BadThreshold();
        for (uint256 i = 0; i < owners_.length; ++i) {
            if (owners_[i] == address(0)) revert ZeroAddress();
        }
        if (volumeThresholds_.length == 0 || volumeThresholds_.length != feeBps_.length) revert BadTierSchedule();
        if (volumeThresholds_[0] != 0) revert BadTierSchedule();
        for (uint256 i = 1; i < volumeThresholds_.length; ++i) {
            if (volumeThresholds_[i] <= volumeThresholds_[i - 1]) revert BadTierSchedule();
        }
        for (uint256 i = 0; i < feeBps_.length; ++i) {
            if (feeBps_[i] > 10000) revert BadTierSchedule();
        }
    }
}
