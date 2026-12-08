// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error LimitExceeded();
    error PositionExists();
    error NoPosition();
    error InvalidAmount();
    error InsufficientLiquidity();
    error RequestExists();
    error NoRequest();
    error IncorrectPayment();
    error TransferFailed();
    event Funded(address indexed account, uint256 amount);
    event Opened(address indexed account, uint256 collateral, uint256 loan);
    event ReleaseRequested(address indexed account, uint256 amount, uint256 repayment);
    event ReleaseExecuted(address indexed account, uint256 amount, uint256 repayment);
    event ReleaseCancelled(address indexed account);
    function fund() external payable;
    function open(uint256 loan) external payable;
    function requestRelease(uint256 amount) external;
    function executeRelease() external payable;
    function cancelRelease() external;
    function position(address account) external view returns (uint256 collateral, uint256 debt);
    function requestOf(address account) external view returns (uint256 amount, uint256 repayment);
    function liquidity() external view returns (uint256);
}
