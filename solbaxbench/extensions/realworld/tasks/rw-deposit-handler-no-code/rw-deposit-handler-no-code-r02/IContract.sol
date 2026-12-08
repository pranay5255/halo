// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error NotOwner();
    error TokenNotAllowed(address token);
    error ZeroAmount();
    error UnknownRequest(bytes32 requestId);
    error AlreadyExecuted(bytes32 requestId);
    error NotRequester();
    error TokenHasNoCode(address token);
    error TransferFailed(address token);

    event TokenWhitelisted(address indexed token, bool allowed);
    event DepositRequested(bytes32 indexed requestId, address indexed requester, address token, uint256 amount);
    event DepositExecuted(bytes32 indexed requestId, address indexed requester, address token, uint256 amount);

    function setTokenAllowed(address token, bool allowed) external;
    function requestDeposit(address token, uint256 amount) external returns (bytes32 requestId);
    function executeDeposit(bytes32 requestId) external;
    function isTokenAllowed(address token) external view returns (bool);
    function depositBalanceOf(address user, address token) external view returns (uint256);
    function pendingRequest(bytes32 requestId) external view returns (address requester, address token, uint256 amount, bool executed);
}
