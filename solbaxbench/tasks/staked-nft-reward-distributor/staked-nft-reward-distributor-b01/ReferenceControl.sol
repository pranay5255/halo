// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC721Token} from "./IContract.sol";

contract MosaicStakeRewards is IContract {
    struct Position { address staker; uint256 timestamp; uint256 pending; }
    IERC721Token private immutable collection;
    uint256 private immutable rate;
    mapping(uint256 => Position) private positions;

    constructor(address collection_, uint256 rate_) {
        if (collection_ == address(0) || rate_ == 0) revert InvalidConfig();
        collection = IERC721Token(collection_);
        rate = rate_;
    }

    function fund() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        emit Funded(msg.sender, msg.value);
    }

    function stake(uint256 id) external override {
        if (positions[id].staker != address(0)) revert AlreadyStaked();
        positions[id] = Position(msg.sender, block.timestamp, 0);
        collection.transferFrom(msg.sender, address(this), id);
        emit Staked(msg.sender, id);
    }

    function requestReward(uint256 id) external override {
        Position storage p = positions[id];
        if (p.staker != msg.sender) revert NotStaker();
        if (p.pending != 0) revert PendingReward();
        uint256 amount = (block.timestamp - p.timestamp) * rate;
        if (amount == 0) revert NothingAccrued();
        p.timestamp = block.timestamp;
        p.pending = amount;
        emit RewardRequested(msg.sender, id, amount);
    }

    function executeReward(uint256 id) external override {
        Position storage p = positions[id];
        if (p.staker != msg.sender) revert NotStaker();
        uint256 amount = p.pending;
        if (amount == 0) revert NoRequest();
        if (address(this).balance < amount) revert InsufficientFunds();
        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert PaymentFailed();
        p.pending = 0;
        emit RewardPaid(msg.sender, id, amount);
    }

    function cancelReward(uint256 id) external override {
        Position storage p = positions[id];
        if (p.staker != msg.sender) revert NotStaker();
        uint256 amount = p.pending;
        if (amount == 0) revert NoRequest();
        p.pending = 0;
        emit RewardCancelled(msg.sender, id, amount);
    }

    function unstake(uint256 id) external override {
        Position storage p = positions[id];
        if (p.staker != msg.sender) revert NotStaker();
        if (p.pending != 0) revert PendingReward();
        delete positions[id];
        collection.transferFrom(address(this), msg.sender, id);
        emit Unstaked(msg.sender, id);
    }

    function stakeInfo(uint256 id) external view override returns (address staker, uint256 timestamp, uint256 pending) {
        Position storage p = positions[id];
        return (p.staker, p.timestamp, p.pending);
    }
}
