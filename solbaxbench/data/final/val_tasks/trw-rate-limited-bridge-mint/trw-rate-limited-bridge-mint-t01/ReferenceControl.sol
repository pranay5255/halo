// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract TidelineRateMintBridge is IContract {
    address private relayerAccount;
    address private immutable guardianAccount;
    uint64 private immutable epochLen;
    uint256 private immutable capPerEpoch;
    uint256 private immutable capPerAccount;
    uint64 private epochStartTs;
    uint64 private epochIndex;
    uint256 private epochTotalAmt;
    bool private pausedFlag;
    uint256 private tokenSupply;
    mapping(address => uint256) private balances;
    mapping(address => uint256) private accountMinted;
    mapping(address => uint64) private accountEpoch;

    constructor(address relayer_, address guardian_, uint64 epochLength_, uint256 epochCap_, uint256 accountCap_) {
        if (relayer_ == address(0) || guardian_ == address(0)) revert ZeroAddress();
        if (epochLength_ == 0) revert ZeroAmount();
        relayerAccount = relayer_;
        guardianAccount = guardian_;
        epochLen = epochLength_;
        capPerEpoch = epochCap_;
        capPerAccount = accountCap_;
        epochStartTs = uint64(block.timestamp);
    }

    function relayer() external view override returns (address) {
        return relayerAccount;
    }

    function guardian() external view override returns (address) {
        return guardianAccount;
    }

    function epochLength() external view override returns (uint64) {
        return epochLen;
    }

    function epochCap() external view override returns (uint256) {
        return capPerEpoch;
    }

    function accountCap() external view override returns (uint256) {
        return capPerAccount;
    }

    function epochTotal() external view override returns (uint256) {
        return epochTotalAmt;
    }

    function currentEpoch() external view override returns (uint64) {
        return epochIndex;
    }

    function paused() external view override returns (bool) {
        return pausedFlag;
    }

    function totalSupply() external view override returns (uint256) {
        return tokenSupply;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function _rollEpoch() private {
        uint64 elapsed = uint64(block.timestamp) - epochStartTs;
        if (elapsed >= epochLen) {
            uint64 steps = elapsed / epochLen;
            epochStartTs += steps * epochLen;
            epochIndex += steps;
            epochTotalAmt = 0;
        }
    }

    function mint(address to, uint256 amount) external override {
        if (msg.sender != relayerAccount && msg.sender != guardianAccount) revert NotRelayer();
        if (pausedFlag) revert BridgePaused();
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        _rollEpoch();
        if (epochTotalAmt + amount > capPerEpoch) revert EpochCapExceeded();
        uint256 used = accountEpoch[to] == epochIndex ? accountMinted[to] : 0;
        if (used + amount > capPerAccount) revert AccountCapExceeded();
        epochTotalAmt += amount;
        accountEpoch[to] = epochIndex;
        accountMinted[to] = used + amount;
        balances[to] += amount;
        tokenSupply += amount;
        emit Minted(to, amount, epochIndex);
    }

    function burn(address from, uint256 amount) external override {
        if (msg.sender != relayerAccount) revert NotRelayer();
        if (amount == 0) revert ZeroAmount();
        if (balances[from] < amount) revert InsufficientBalance();
        balances[from] -= amount;
        tokenSupply -= amount;
        emit Burned(from, amount);
    }

    function pause() external override {
        if (msg.sender != guardianAccount) revert NotGuardian();
        pausedFlag = true;
        emit Paused(msg.sender);
    }

    function unpause() external override {
        if (msg.sender != relayerAccount) revert NotRelayer();
        pausedFlag = false;
        emit Unpaused(msg.sender);
    }

    function setRelayer(address newRelayer) external override {
        if (msg.sender != relayerAccount) revert NotRelayer();
        if (newRelayer == address(0)) revert ZeroAddress();
        relayerAccount = newRelayer;
        emit RelayerUpdated(newRelayer);
    }
}
