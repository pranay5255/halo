// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IERC20Permit is IERC20 {
    function permit(address owner, address spender, uint256 value, uint256 deadline, uint8 v, bytes32 r, bytes32 s) external;
}

interface IContract {
    error ZeroAddress();
    error ZeroAmount();
    error UnknownRequest();
    error AlreadyExecuted();
    error NotReady();
    error PermitFailed();
    error TransferFailed();

    event DepositRequested(uint256 indexed requestId, address indexed user, address indexed token, uint256 amount, uint256 executeAfter);
    event DepositExecuted(uint256 indexed requestId, address indexed user, address indexed token, uint256 amount);

    function DELAY() external view returns (uint256);
    function requestDeposit(address user, address token, uint256 amount, uint256 deadline, uint8 v, bytes32 r, bytes32 s) external returns (uint256 requestId);
    function executeDeposit(uint256 requestId) external;
    function balanceOf(address token, address user) external view returns (uint256);
    function totalDeposited(address token) external view returns (uint256);
    function getRequest(uint256 requestId) external view returns (address user, address token, uint256 amount, uint256 deadline, uint256 executeAfter, bool executed);
}
