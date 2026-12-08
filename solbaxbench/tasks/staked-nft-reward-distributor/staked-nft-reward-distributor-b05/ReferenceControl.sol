// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, ICollectibleToken} from "./IContract.sol";

contract ThornGalleryStaking is IContract {
    address private immutable administrator;
    address private immutable token;
    address private currentOperator;
    uint256 private available;
    mapping(uint256 => address) private stakers;
    mapping(uint256 => uint256) private rewards;

    constructor(address collection_, address operator_) {
        if (collection_ == address(0) || operator_ == address(0)) revert BadAddress();
        administrator = msg.sender;
        token = collection_;
        currentOperator = operator_;
    }

    function admin() external view override returns (address) { return administrator; }
    function operator() external view override returns (address) { return currentOperator; }
    function collection() external view override returns (address) { return token; }
    function budget() external view override returns (uint256) { return available; }
    function stakerOf(uint256 id) external view override returns (address) { return stakers[id]; }
    function rewardOf(uint256 id) external view override returns (uint256) { return rewards[id]; }

    function setOperator(address next) external override {
        if (msg.sender != administrator) revert Unauthorized();
        if (next == address(0)) revert BadAddress();
        currentOperator = next;
        emit OperatorSet(next);
    }

    function fund() external payable override {
        if (msg.sender != administrator) revert Unauthorized();
        if (msg.value == 0) revert ZeroAmount();
        available += msg.value;
        emit Funded(msg.value);
    }

    function stake(uint256 id) external override {
        if (stakers[id] != address(0)) revert AlreadyStaked();
        stakers[id] = msg.sender;
        ICollectibleToken(token).transferFrom(msg.sender, address(this), id);
        emit Staked(msg.sender, id);
    }

    function allocate(uint256 id, uint256 amount) external override {
        if (msg.sender != currentOperator) revert Unauthorized();
        if (stakers[id] == address(0)) revert NotStaked();
        if (amount == 0) revert ZeroAmount();
        if (amount > available) revert InsufficientBudget();
        available -= amount;
        rewards[id] += amount;
        emit Allocated(id, amount);
    }

    function claim(uint256 id) external override {
        address owner = stakers[id];
        if (owner == address(0)) revert NotStaked();
        if (msg.sender != owner) revert Unauthorized();
        uint256 amount = rewards[id];
        if (amount == 0) revert ZeroAmount();
        (bool ok, ) = owner.call{value: amount}("");
        if (!ok) revert TransferFailed();
        rewards[id] = 0;
        emit Claimed(owner, id, amount);
    }

    function unstake(uint256 id) external override {
        address owner = stakers[id];
        if (owner == address(0)) revert NotStaked();
        if (msg.sender != owner) revert Unauthorized();
        if (rewards[id] != 0) revert RewardPending();
        delete stakers[id];
        ICollectibleToken(token).transferFrom(address(this), owner, id);
        emit Unstaked(owner, id);
    }
}
