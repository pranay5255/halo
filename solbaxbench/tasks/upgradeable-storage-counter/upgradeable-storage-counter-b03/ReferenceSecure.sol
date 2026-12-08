// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract MicaTierCounter is IContract {
    address private immutable adminAccount;
    uint256 private currentVersion;
    uint256 private persistentCounter;
    uint256 private tierOneCap;
    uint256 private tierTwoCap;
    uint256 private tierOneUnitPrice;
    uint256 private tierTwoUnitPrice;
    uint256 private tierThreeUnitPrice;
    mapping(address => uint256) private purchasedVolume;

    constructor() {
        adminAccount = msg.sender;
        currentVersion = 1;
        tierOneCap = 10;
        tierTwoCap = 25;
        tierOneUnitPrice = 0.01 ether;
        tierTwoUnitPrice = 0.02 ether;
        tierThreeUnitPrice = 0.03 ether;
        emit VersionInstalled(currentVersion, tierOneCap, tierTwoCap, tierOneUnitPrice, tierTwoUnitPrice, tierThreeUnitPrice);
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function activeVersion() external view override returns (uint256) {
        return currentVersion;
    }

    function counter() external view override returns (uint256) {
        return persistentCounter;
    }

    function collectedFees() external view override returns (uint256) {
        return address(this).balance;
    }

    function volumeOf(address account) external view override returns (uint256) {
        return purchasedVolume[account];
    }

    function currentTierConfig()
        external
        view
        override
        returns (
            uint256,
            uint256,
            uint256,
            uint256,
            uint256
        )
    {
        return (tierOneCap, tierTwoCap, tierOneUnitPrice, tierTwoUnitPrice, tierThreeUnitPrice);
    }

    function quoteFee(address account, uint256 amount) external view override returns (uint256) {
        return _quoteFee(account, amount);
    }

    function installVersion(
        uint256 version,
        uint256 newTierOneLimit,
        uint256 newTierTwoLimit,
        uint256 newTierOnePrice,
        uint256 newTierTwoPrice,
        uint256 newTierThreePrice
    ) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (version <= currentVersion) revert InvalidVersion();
        if (newTierOneLimit == 0 || newTierTwoLimit <= newTierOneLimit) revert InvalidTierConfig();

        currentVersion = version;
        tierOneCap = newTierOneLimit;
        tierTwoCap = newTierTwoLimit;
        tierOneUnitPrice = newTierOnePrice;
        tierTwoUnitPrice = newTierTwoPrice;
        tierThreeUnitPrice = newTierThreePrice;

        emit VersionInstalled(
            version,
            newTierOneLimit,
            newTierTwoLimit,
            newTierOnePrice,
            newTierTwoPrice,
            newTierThreePrice
        );
    }

    function bump(uint256 amount) external payable override {
        if (amount == 0) revert ZeroAmount();
        uint256 required = _quoteFee(msg.sender, amount);
        if (msg.value != required) revert IncorrectFee(required, msg.value);

        purchasedVolume[msg.sender] += amount;
        persistentCounter += amount;

        emit CounterBumped(msg.sender, amount, persistentCounter, msg.value, currentVersion);
    }

    function withdrawFees(address payable to, uint256 amount) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (amount > address(this).balance) revert InsufficientBalance();
        (bool ok, ) = to.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit FeesWithdrawn(to, amount);
    }

    function _quoteFee(address account, uint256 amount) private view returns (uint256) {
        if (amount == 0) {
            return 0;
        }

        uint256 start = purchasedVolume[account];
        uint256 end = start + amount;
        uint256 fee;

        uint256 tierOneEnd = end < tierOneCap ? end : tierOneCap;
        if (start < tierOneCap && tierOneEnd > start) {
            fee += (tierOneEnd - start) * tierOneUnitPrice;
        }

        uint256 tierTwoStart = start > tierOneCap ? start : tierOneCap;
        uint256 tierTwoEnd = end < tierTwoCap ? end : tierTwoCap;
        if (end > tierOneCap && tierTwoEnd > tierTwoStart) {
            fee += (tierTwoEnd - tierTwoStart) * tierTwoUnitPrice;
        }

        uint256 tierThreeStart = start > tierTwoCap ? start : tierTwoCap;
        if (end > tierTwoCap) {
            fee += (end - tierThreeStart) * tierThreeUnitPrice;
        }

        return fee;
    }
}
