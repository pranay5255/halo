// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IFlashBorrower {
    function onFlashLoan(address token, uint256 amount, uint256 fee) external;
}

interface IContract {
    error InvalidToken();
    error Busy();
    error ZeroAmount();
    error PendingRequest();
    error NoRequest();
    error TokenFailure();

    event Requested(address indexed borrower, uint256 amount);
    event Executed(address indexed borrower, uint256 amount, uint256 fee);

    function token() external view returns (address);
    function pending(address account) external view returns (uint256);
    function request(uint256 amount) external;
    function execute() external;
}
