// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IERC721} from "./IContract.sol";

contract FableStakeRewardDesk is IContract {
    struct Position {
        address staker;
        uint256 checkpoint;
        uint256 pending;
        bool active;
    }

    IERC721 private immutable collection;
    IERC20 private immutable reward;
    uint256 private immutable units;
    mapping(uint256 => Position) private positions;

    constructor(address collection_, address reward_, uint256 rate_) {
        if (collection_.code.length == 0 || reward_.code.length == 0 || rate_ == 0) revert InvalidConfig();
        collection = IERC721(collection_);
        reward = IERC20(reward_);
        units = rate_;
    }

    function stake(uint256 id) external override {
        if (positions[id].staker != address(0)) revert AlreadyStaked();
        positions[id] = Position(msg.sender, block.timestamp, 0, true);
        collection.transferFrom(msg.sender, address(this), id);
        emit Staked(msg.sender, id);
    }

    function request(uint256 id) external override {
        Position storage p = positions[id];
        if (p.staker != msg.sender) revert NotStaker();
        if (p.pending != 0) revert PendingExists();
        if (!p.active) revert NotActive();
        uint256 amount = (block.timestamp - p.checkpoint) * units;
        if (amount == 0) revert NoReward();
        p.checkpoint = block.timestamp;
        p.pending = amount;
        emit Requested(msg.sender, id, amount);
    }

    function execute(uint256 id) external override {
        Position storage p = positions[id];
        if (p.staker != msg.sender) revert NotStaker();
        uint256 amount = p.pending;
        if (amount == 0) revert NoReward();
        p.pending = 0;
        if (!p.active) delete positions[id];
        if (!reward.transfer(msg.sender, amount)) revert PaymentFailed();
        emit Paid(msg.sender, id, amount);
    }

    function unstake(uint256 id) external override {
        Position storage p = positions[id];
        if (p.staker != msg.sender) revert NotStaker();
        if (p.pending != 0) revert PendingExists();
        if (!p.active) revert NotActive();
        uint256 amount = (block.timestamp - p.checkpoint) * units;
        if (amount != 0) {
            p.pending = amount;
            p.checkpoint = block.timestamp;
            p.active = false;
            emit Requested(msg.sender, id, amount);
        } else {
            delete positions[id];
        }
        collection.transferFrom(address(this), msg.sender, id);
        emit Unstaked(msg.sender, id);
    }

    function position(uint256 id) external view override returns (address staker, uint256 checkpoint, uint256 pending, bool active) {
        Position storage p = positions[id];
        return (p.staker, p.checkpoint, p.pending, p.active);
    }

    function rate() external view override returns (uint256) {
        return units;
    }
}
