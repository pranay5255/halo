// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidSetting();
    error AlreadyPending();
    error AdministratorRequired();
    error NoPending();
    error NotDue();
    event SettingScheduled(uint8 indexed key, uint64 value, uint256 dueAt);
    event SettingApplied(uint8 indexed key, uint64 value);
    function current(uint8 key) external view returns (uint64);
    function pending(uint8 key) external view returns (uint64, uint256);
    function schedule(uint8 key, uint64 value) external;
    function applyChange(uint8 key) external;
    function cancel(uint8 key) external;
    event SettingCancelled(uint8 indexed key);
}
