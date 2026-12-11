// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract SaltmarshTierBridge is IContract {
    address private immutable adminAccount;
    address private relayerAccount;
    address private guardianAccount;
    bool private pausedFlag;
    uint64 private epochLengthStorage;
    uint256 private epochLimit;
    uint256 private recipientLimit;
    uint256 private supply;
    uint256 private mintedAmount;
    uint256 private burnedAmount;
    uint256 private feesAccrued;
    mapping(uint64 => uint256) private epochUsedOf;
    mapping(address => mapping(uint64 => uint256)) private recipientUsedOf;
    mapping(address => uint256) private balances;

    uint256 private constant MID_TIER = 1000e18;
    uint256 private constant TOP_TIER = 10000e18;

    constructor(address relayer, address guardian, uint64 epochLength, uint256 epochCap) {
        if (relayer == address(0) || guardian == address(0)) revert ZeroAddress();
        if (epochLength == 0) revert ZeroEpochLength();
        if (epochCap == 0) revert ZeroAmount();
        adminAccount = msg.sender;
        relayerAccount = relayer;
        guardianAccount = guardian;
        epochLengthStorage = epochLength;
        epochLimit = epochCap;
        recipientLimit = type(uint256).max;
    }

    function _currentEpoch() private view returns (uint64) {
        return uint64(block.timestamp / epochLengthStorage);
    }

    function _feeFor(uint256 amount) private pure returns (uint256) {
        uint256 bps = 40;
        if (amount >= TOP_TIER) {
            bps = 5;
        } else if (amount >= MID_TIER) {
            bps = 20;
        }
        return (amount * bps) / 10000;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function relayer() external view override returns (address) {
        return relayerAccount;
    }

    function guardian() external view override returns (address) {
        return guardianAccount;
    }

    function paused() external view override returns (bool) {
        return pausedFlag;
    }

    function epochLength() external view override returns (uint64) {
        return epochLengthStorage;
    }

    function epochCap() external view override returns (uint256) {
        return epochLimit;
    }

    function recipientCap() external view override returns (uint256) {
        return recipientLimit;
    }

    function currentEpoch() external view override returns (uint64) {
        return _currentEpoch();
    }

    function epochUsed() external view override returns (uint256) {
        return epochUsedOf[_currentEpoch()];
    }

    function recipientUsed(address account) external view override returns (uint256) {
        return recipientUsedOf[account][_currentEpoch()];
    }

    function mintedTotal() external view override returns (uint256) {
        return mintedAmount;
    }

    function burnedTotal() external view override returns (uint256) {
        return burnedAmount;
    }

    function feeAccrued() external view override returns (uint256) {
        return feesAccrued;
    }

    function totalSupply() external view override returns (uint256) {
        return supply;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function setRelayer(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (account == address(0)) revert ZeroAddress();
        relayerAccount = account;
        emit RelayerUpdated(account);
    }

    function setGuardian(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (account == address(0)) revert ZeroAddress();
        guardianAccount = account;
        emit GuardianUpdated(account);
    }

    function setEpochCap(uint256 cap) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (cap == 0) revert ZeroAmount();
        epochLimit = cap;
        emit EpochCapUpdated(cap);
    }

    function setRecipientCap(uint256 cap) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (cap == 0) revert ZeroAmount();
        recipientLimit = cap;
        emit RecipientCapUpdated(cap);
    }

    function pause() external override {
        if (msg.sender != guardianAccount) revert NotGuardian();
        if (pausedFlag) revert AlreadyPaused();
        pausedFlag = true;
        emit Paused(msg.sender);
    }

    function unpause() external override {
        if (msg.sender != adminAccount && msg.sender != guardianAccount) revert NotAdmin();
        if (!pausedFlag) revert NotPaused();
        pausedFlag = false;
        emit Unpaused(msg.sender);
    }

    function bridgeMint(address to, uint256 amount) external override {
        if (msg.sender != relayerAccount) revert NotRelayer();
        if (pausedFlag) revert BridgePaused();
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        uint256 fee = _feeFor(amount);
        uint256 netAmount = amount - fee;
        uint64 epoch = _currentEpoch();
        if (epochUsedOf[epoch] + amount > epochLimit) revert EpochCapExceeded();
        if (recipientUsedOf[to][epoch] + netAmount > recipientLimit) revert RecipientCapExceeded();
        epochUsedOf[epoch] += amount;
        recipientUsedOf[to][epoch] += netAmount;
        balances[to] += netAmount;
        supply += netAmount;
        mintedAmount += netAmount;
        feesAccrued += fee;
        emit Minted(to, amount, fee, netAmount, epoch);
    }

    function bridgeBurn(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (balances[msg.sender] < amount) revert InsufficientBalance();
        balances[msg.sender] -= amount;
        supply -= amount;
        burnedAmount += amount;
        emit Burned(msg.sender, amount);
    }

    function transfer(address to, uint256 amount) external override {
        if (pausedFlag) revert BridgePaused();
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (balances[msg.sender] < amount) revert InsufficientBalance();
        balances[msg.sender] -= amount;
        balances[to] += amount;
        emit Transfer(msg.sender, to, amount);
    }
}
