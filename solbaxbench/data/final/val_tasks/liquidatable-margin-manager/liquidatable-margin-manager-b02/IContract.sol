// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function latestPrice() external view returns (int256 price, uint256 updatedAt);
}

interface IContract {
    error ZeroAmount();
    error ExcessRepayment();
    error InsufficientMargin();
    error TransferFailed();
    error PendingRequest();
    error HealthyPosition();
    error MissingRequest();
    error NotRequester();
    error TooEarly();
    error InvalidPrice();
    error StalePrice();
    event Deposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount);
    event Repaid(address indexed account, uint256 amount);
    event SettlementRequested(address indexed account, address indexed requester, uint256 time, uint256 price);
    event SettlementCancelled(address indexed account, address indexed requester);
    event Settled(address indexed account, address indexed requester, uint256 debt, uint256 collateral);
    function token() external view returns (address);
    function feed() external view returns (address);
    function position(address account) external view returns (uint256 collateral, uint256 debt);
    function pending(address account) external view returns (address requester, uint256 time, uint256 price);
    function deposit(uint256 amount) external;
    function borrow(uint256 amount) external;
    function repay(uint256 amount) external;
    function requestSettlement(address account) external;
    function executeSettlement(address account) external;
    function cancelSettlement(address account) external;
}
