// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract WillowShiftStakePool is IContract {
    IERC20 private immutable asset;
    address private immutable owner;
    address private officer;
    uint256 private currentRate;
    uint256 private total;
    uint256 private reserve;
    uint256 private index;
    uint256 private lastTime;
    bool private locked;
    mapping(address => uint256) private principal;
    mapping(address => uint256) private paidIndex;
    mapping(address => uint256) private accrued;

    constructor(address token_, address operator_) {
        if (token_ == address(0) || operator_ == address(0)) revert ZeroAddress();
        asset = IERC20(token_);
        owner = msg.sender;
        officer = operator_;
        lastTime = block.timestamp;
    }

    modifier lock() {
        if (locked) revert Busy();
        locked = true;
        _;
        locked = false;
    }

    function token() external view override returns (address) { return address(asset); }
    function admin() external view override returns (address) { return owner; }
    function operator() external view override returns (address) { return officer; }
    function rate() external view override returns (uint256) { return currentRate; }
    function totalStaked() external view override returns (uint256) { return total; }
    function rewardReserve() external view override returns (uint256) { return reserve; }
    function stakeOf(address account) external view override returns (uint256) { return principal[account]; }
    function earned(address account) external view override returns (uint256) {
        uint256 latest = index + (block.timestamp - lastTime) * currentRate;
        return accrued[account] + principal[account] * (latest - paidIndex[account]) / 1e18;
    }
    function updateGlobal() private {
        index += (block.timestamp - lastTime) * currentRate;
        lastTime = block.timestamp;
    }
    function checkpoint(address account) private {
        updateGlobal();
        accrued[account] += principal[account] * (index - paidIndex[account]) / 1e18;
        paidIndex[account] = index;
    }
    function setOperator(address next) external override {
        if (msg.sender != owner) revert Unauthorized();
        if (next == address(0)) revert ZeroAddress();
        officer = next;
        emit OperatorSet(next);
    }
    function setRate(uint256 next) external override {
        if (msg.sender != officer) revert Unauthorized();
        updateGlobal();
        currentRate = next;
        emit RateSet(next);
    }
    function fund(uint256 amount) external override lock {
        if (msg.sender != officer) revert Unauthorized();
        if (amount == 0) revert ZeroAmount();
        uint256 beforeBalance = asset.balanceOf(address(this));
        if (!asset.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        uint256 received = asset.balanceOf(address(this)) - beforeBalance;
        if (received == 0) revert ZeroAmount();
        reserve += received;
        emit Funded(msg.sender, amount, received);
    }
    function stake(uint256 amount) external override lock {
        if (amount == 0) revert ZeroAmount();
        checkpoint(msg.sender);
        uint256 beforeBalance = asset.balanceOf(address(this));
        if (!asset.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        uint256 received = asset.balanceOf(address(this)) - beforeBalance;
        if (received == 0) revert ZeroAmount();
        principal[msg.sender] += received;
        total += received;
        emit Staked(msg.sender, amount, received);
    }
    function withdraw(uint256 amount) external override lock {
        if (amount == 0) revert ZeroAmount();
        if (amount > principal[msg.sender]) revert InsufficientStake();
        checkpoint(msg.sender);
        principal[msg.sender] -= amount;
        total -= amount;
        if (!asset.transfer(msg.sender, amount)) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }
    function claim() external override lock {
        checkpoint(msg.sender);
        uint256 amount = accrued[msg.sender];
        if (amount == 0) revert NoReward();
        if (amount > reserve) revert InsufficientReserve();
        accrued[msg.sender] = 0;
        reserve -= amount;
        if (!asset.transfer(msg.sender, amount)) revert TransferFailed();
        emit Claimed(msg.sender, amount);
    }
}
