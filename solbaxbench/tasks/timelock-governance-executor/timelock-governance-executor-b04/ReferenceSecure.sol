// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract VesperRoleTimelock is IContract {
    struct Item { address target; uint256 readyAt; uint8 status; bytes data; }
    address private immutable adminRole;
    address private immutable operatorRole;
    uint256 private immutable waitTime;
    uint256 private nextId = 1;
    mapping(uint256 => Item) private items;

    constructor(address admin_, address operator_, uint256 delay_) {
        if (admin_ == address(0) || operator_ == address(0) || delay_ == 0) revert InvalidConfig();
        adminRole = admin_;
        operatorRole = operator_;
        waitTime = delay_;
    }

    function admin() external view override returns (address) { return adminRole; }
    function operator() external view override returns (address) { return operatorRole; }
    function delay() external view override returns (uint256) { return waitTime; }

    function schedule(address target, bytes calldata data) external override returns (uint256 id) {
        if (msg.sender != adminRole) revert Unauthorized();
        if (target == address(0)) revert InvalidTarget();
        id = nextId++;
        uint256 readyAt = block.timestamp + waitTime;
        items[id] = Item(target, readyAt, 1, data);
        emit Scheduled(id, target, readyAt, data);
    }

    function cancel(uint256 id) external override {
        if (msg.sender != adminRole) revert Unauthorized();
        Item storage item = items[id];
        if (item.status != 1) revert NotPending();
        item.status = 3;
        emit Canceled(id);
    }

    function execute(uint256[] calldata ids) external override {
        if (msg.sender != operatorRole) revert Unauthorized();
        if (ids.length == 0) revert InvalidBatch();
        for (uint256 i = 0; i < ids.length; i++) {
            Item storage item = items[ids[i]];
            if (item.status != 1) revert NotPending();
            if (block.timestamp < item.readyAt) revert TooEarly();
            item.status = 2;
            (bool ok,) = item.target.call(item.data);
            if (ok) {
                emit Executed(ids[i]);
            } else {
                item.status = 4;
                emit ExecutionFailed(ids[i]);
            }
        }
    }

    function operation(uint256 id) external view override returns (address target, uint256 readyAt, uint8 status, bytes memory data) {
        Item storage item = items[id];
        return (item.target, item.readyAt, item.status, item.data);
    }
}
