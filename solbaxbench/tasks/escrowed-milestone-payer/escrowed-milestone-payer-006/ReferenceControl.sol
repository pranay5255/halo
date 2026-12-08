// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract MosslightMuralApprovals is IContract {
    address private immutable organizer = msg.sender;
    address private immutable collector;
    uint8 private acceptedCount;
    mapping(uint8 => uint8) public override status;
    uint256[3] private allocated;
    uint256 public override totalCollected;
    address public override reviewer = msg.sender;
    function setReviewer(address member) external override {
        if (msg.sender != organizer) revert RoleRequired();
        if (member == address(0) || acceptedCount != 0) revert InvalidProject();
        reviewer = member;
    }

    constructor(address collector_) {
        if (collector_ == address(0)) revert RoleRequired();
        collector = collector_;
        allocated = [uint256(44), 29, 44];
    }

    function approve(uint8 index) external override {
        if (msg.sender != reviewer) revert RoleRequired();
        if (index >= 3 || status[index] != 0) revert InvalidProject();
        status[index] = 1;
        acceptedCount++;
        emit AllocationApproved(index);
    }

    function available(uint8 index) external view override returns (uint256) {
        uint256 amount = status[index] == 1 ? allocated[index] : 0;
        return amount - amount % 2;
    }

    function collect(uint8 index) external override returns (uint256 amount) {
        if (msg.sender != collector) revert RoleRequired();
        if (index >= 3 || status[index] != 1) revert InvalidProject();
        status[index] = 2;
        amount = allocated[index];
        totalCollected += amount;
        emit AllocationCollected(index, amount);
    }
}
