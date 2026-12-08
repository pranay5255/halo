// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IHookToken {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error ZeroAmount();
    error UnknownRequest();
    error RequestAlreadyExecuted();
    error DelayNotElapsed();
    error InsufficientBalance();
    error NotToken();
    error TransferFailed();

    event SupplyRequested(bytes32 indexed id, address indexed user, uint256 amount, uint256 unlockAt);
    event SupplyExecuted(bytes32 indexed id, address indexed user, uint256 amount);
    event WithdrawRequested(bytes32 indexed id, address indexed user, uint256 amount, uint256 unlockAt);
    event WithdrawExecuted(bytes32 indexed id, address indexed user, uint256 amount);

    function token() external view returns (address);
    function delay() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function totalDeposited() external view returns (uint256);
    function supplyRequest(bytes32 id) external view returns (uint256 amount, uint256 unlockAt, bool executed);
    function withdrawRequest(bytes32 id) external view returns (uint256 amount, uint256 unlockAt, bool executed);
    function requestSupply(uint256 amount) external returns (bytes32 id);
    function requestWithdraw(uint256 amount) external returns (bytes32 id);
    function executeSupply(bytes32 id) external;
    function executeWithdraw(bytes32 id) external;
    function onHookTransfer(address from, address to, uint256 amount) external returns (bytes4);
}
