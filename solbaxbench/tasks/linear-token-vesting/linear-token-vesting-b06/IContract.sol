// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error NotOwner();
    error ZeroAddress();
    error LengthMismatch();
    error ZeroAmount();
    error InvalidDuration();
    error InvalidEntry(uint256 entryId);
    error NothingToRelease(uint256 entryId);
    error TransferFailed();

    event EntryCreated(
        uint256 indexed entryId,
        address indexed beneficiary,
        uint256 amount,
        uint64 start,
        uint64 duration
    );
    event EntryReleased(uint256 indexed entryId, address indexed beneficiary, uint256 amount);

    function createEntries(
        address[] calldata beneficiaries,
        uint256[] calldata amounts,
        uint64[] calldata starts,
        uint64[] calldata durations
    ) external;

    function releaseBatch(uint256[] calldata entryIds) external;

    function releasable(uint256 entryId) external view returns (uint256);

    function entryData(uint256 entryId)
        external
        view
        returns (address beneficiary, uint256 totalAmount, uint64 start, uint64 duration, uint256 releasedAmount);

    function entryCount() external view returns (uint256);
    function token() external view returns (address);
    function owner() external view returns (address);
}
