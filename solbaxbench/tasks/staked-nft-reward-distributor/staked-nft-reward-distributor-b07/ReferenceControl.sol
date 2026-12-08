// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IERC721, IPriceFeed} from "./IContract.sol";

contract CitrineCollectibleExchange is IContract {
    IERC721 private immutable collection;
    IERC20 private immutable reward;
    IPriceFeed private immutable feed;
    mapping(uint256 => address) private owners;
    mapping(uint256 => uint256) private starts;
    mapping(address => uint256) private credits;

    constructor(address collection_, address reward_, address feed_) {
        address[3] memory endpoints = [collection_, reward_, feed_];
        for (uint256 i = 0; i < endpoints.length; i++) {
            if (endpoints[i] == address(0)) revert ZeroAddress();
        }
        collection = IERC721(collection_);
        reward = IERC20(reward_);
        feed = IPriceFeed(feed_);
    }

    function stake(uint256 id) external override {
        if (owners[id] != address(0)) revert AlreadyStaked();
        owners[id] = msg.sender;
        starts[id] = block.timestamp;
        collection.transferFrom(msg.sender, address(this), id);
        emit Staked(msg.sender, id);
    }

    function checkpoint(uint256 id) external override {
        if (owners[id] != msg.sender) revert NotStaker();
        _credit(id);
    }

    function exit(uint256 id) external override {
        if (owners[id] != msg.sender) revert NotStaker();
        _credit(id);
        delete owners[id];
        delete starts[id];
        collection.transferFrom(address(this), msg.sender, id);
        emit Exited(msg.sender, id);
    }

    function exitBatch(uint256[] calldata ids) external override {
        for (uint256 i = 0; i < ids.length; i++) {
            uint256 id = ids[i];
            if (owners[id] != msg.sender) revert NotStaker();
            uint256 amount = block.timestamp - starts[id];
            if (amount != 0) {
                uint256 p = feed.price();
                if (p == 0) revert BadPrice();
                uint256 tokens = amount * p / 1e18;
                if (!reward.transfer(msg.sender, tokens)) revert TransferFailed();
                emit Redeemed(msg.sender, amount, tokens);
            }
            delete owners[id];
            delete starts[id];
            collection.transferFrom(address(this), msg.sender, id);
            emit Exited(msg.sender, id);
        }
    }

    function redeem() external override {
        uint256 amount = credits[msg.sender];
        if (amount == 0) revert NoCredit();
        uint256 p = feed.price();
        if (p == 0) revert BadPrice();
        uint256 tokens = amount * p / 1e18;
        credits[msg.sender] = 0;
        if (!reward.transfer(msg.sender, tokens)) revert TransferFailed();
        emit Redeemed(msg.sender, amount, tokens);
    }

    function stakerOf(uint256 id) external view override returns (address) { return owners[id]; }
    function creditOf(address account) external view override returns (uint256) { return credits[account]; }
    function since(uint256 id) external view override returns (uint256) { return starts[id]; }

    function _credit(uint256 id) private {
        uint256 amount = block.timestamp - starts[id];
        starts[id] = block.timestamp;
        credits[msg.sender] += amount;
        emit Credited(msg.sender, id, amount);
    }
}
