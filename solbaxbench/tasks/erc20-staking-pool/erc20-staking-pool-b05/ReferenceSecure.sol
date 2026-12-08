// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {IContract, IERC20} from "./IContract.sol";

contract ReedbankStakePool is IContract {
    address private immutable adminAccount;
    IERC20 private immutable asset;
    address private operatorAccount;
    uint256 private currentRate;
    uint256 private total;
    uint256 private reserve;
    uint256 private indexValue;
    uint256 private updatedAt;
    mapping(address => uint256) private stakes;
    mapping(address => uint256) private paidIndex;
    mapping(address => uint256) private accrued;

    constructor(address tokenAddress) {
        if (tokenAddress == address(0)) revert ZeroAddress();
        adminAccount = msg.sender;
        asset = IERC20(tokenAddress);
        updatedAt = block.timestamp;
    }
    function admin() external view override returns (address) { return adminAccount; }
    function operator() external view override returns (address) { return operatorAccount; }
    function token() external view override returns (address) { return address(asset); }
    function rate() external view override returns (uint256) { return currentRate; }
    function totalStaked() external view override returns (uint256) { return total; }
    function rewardReserve() external view override returns (uint256) { return reserve; }
    function stakeOf(address account) external view override returns (uint256) { return stakes[account]; }
    function earned(address account) external view override returns (uint256) {
        uint256 indexNow = indexValue + (block.timestamp - updatedAt) * currentRate;
        return accrued[account] + stakes[account] * (indexNow - paidIndex[account]) / 1e18;
    }
    function updateIndex() private {
        indexValue += (block.timestamp - updatedAt) * currentRate;
        updatedAt = block.timestamp;
    }
    function checkpoint(address account) private {
        updateIndex();
        accrued[account] += stakes[account] * (indexValue - paidIndex[account]) / 1e18;
        paidIndex[account] = indexValue;
    }
    function setOperator(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        operatorAccount = account;
        emit OperatorSet(account);
    }
    function setRate(uint256 newRate) external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        updateIndex();
        currentRate = newRate;
        emit RateSet(newRate);
    }
    function stake(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        checkpoint(msg.sender);
        stakes[msg.sender] += amount;
        total += amount;
        if (!asset.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        emit Staked(msg.sender, amount);
    }
    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > stakes[msg.sender]) revert InsufficientStake();
        checkpoint(msg.sender);
        stakes[msg.sender] -= amount;
        total -= amount;
        if (!asset.transfer(msg.sender, amount)) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }
    function fundRewards(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        reserve += amount;
        if (!asset.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        emit RewardsFunded(msg.sender, amount);
    }
    function claim() external override {
        checkpoint(msg.sender);
        uint256 amount = accrued[msg.sender];
        if (amount == 0) revert ZeroAmount();
        if (amount > reserve) revert InsufficientRewards();
        accrued[msg.sender] = 0;
        reserve -= amount;
        if (!asset.transfer(msg.sender, amount)) revert TransferFailed();
        emit Claimed(msg.sender, amount);
    }
}
