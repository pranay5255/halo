// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract OrchardFeeSchedule is IContract {
    address private immutable administrator = msg.sender;
    mapping(uint8 => uint64) private liveValue;
    mapping(uint8 => uint64) private nextValue;
    mapping(uint8 => uint256) private due;

    function current(uint8 key) external view override returns (uint64) {
        return liveValue[key];
    }

    function pending(uint8 key) external view override returns (uint64, uint256) {
        return (nextValue[key], due[key]);
    }

    function schedule(uint8 key, uint64 value) external override {
        if (msg.sender != administrator) revert AdministratorRequired();
        if (key > 1 || value > 100) revert InvalidSetting();
        if (due[key] != 0) revert AlreadyPending();
        nextValue[key] = value;
        due[key] = block.timestamp + 172800;
        emit SettingScheduled(key, value, due[key]);
    }

    function applyChange(uint8 key) external override {
        if (msg.sender != administrator) revert AdministratorRequired();
        uint256 readyAt = due[key];
        if (readyAt == 0) revert NoPending();
        if (block.timestamp < readyAt) revert NotDue();
        uint64 proposed = nextValue[key];
        liveValue[key] = proposed;
        delete due[key];
        delete nextValue[key];
        emit SettingApplied(key, proposed);
    }

    function cancel(uint8 key) external override {
        if (msg.sender != administrator) revert AdministratorRequired();
        if (due[key] == 0) revert NoPending();
        liveValue[key] = nextValue[key];
        delete due[key];
        delete nextValue[key];
        emit SettingCancelled(key);
    }
}
