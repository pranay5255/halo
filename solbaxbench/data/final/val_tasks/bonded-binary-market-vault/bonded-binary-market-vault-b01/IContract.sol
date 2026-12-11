// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotResolver();
    error InvalidOutcome();
    error ZeroAmount();
    error CapExceeded();
    error AlreadySettled();
    error NotSettled();
    error NothingToRedeem();
    error TransferFailed();

    event Contributed(address indexed account, uint8 outcome, uint256 amount);
    event CapUpdated(uint256 newCap);
    event Settled(uint8 winningOutcome);
    event Redeemed(address indexed account, uint256 amount);

    function resolver() external view returns (address);
    function cap() external view returns (uint256);
    function totalPool() external view returns (uint256);
    function outcomePool(uint8 outcome) external view returns (uint256);
    function contributed(address account, uint8 outcome) external view returns (uint256);
    function isSettled() external view returns (bool);
    function winningOutcome() external view returns (uint8);
    function setCap(uint256 newCap) external;
    function contribute(uint8 outcome) external payable;
    function settle(uint8 winningOutcome) external;
    function redeem() external;
}
