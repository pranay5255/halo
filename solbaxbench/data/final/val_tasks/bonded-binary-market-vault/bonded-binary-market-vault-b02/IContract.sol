// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error Closed();
    error BadSide();
    error ZeroAmount();
    error LimitExceeded();
    error Unauthorized();
    error NoWinners();
    error NotSettled();
    error PendingRequest();
    error InsufficientUnits();
    error NoRequest();
    error TransferFailed();

    event Bonded(address indexed account, uint8 indexed side, uint256 amount);
    event Settled(uint8 indexed side, uint256 pot, uint256 winningUnits);
    event Requested(address indexed account, uint256 units, uint256 payout);
    event Executed(address indexed account, uint256 payout);

    function bond(uint8 side) external payable;
    function settle(uint8 side) external;
    function request(uint256 units) external;
    function execute() external;
    function unitsOf(address account, uint8 side) external view returns (uint256);
    function pendingOf(address account) external view returns (bool exists, uint256 payout);
    function market() external view returns (bool settled, uint8 winningSide, uint256 pot, uint256 winningUnits);
}
