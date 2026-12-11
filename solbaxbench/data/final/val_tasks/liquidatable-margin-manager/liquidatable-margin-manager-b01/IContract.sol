// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error BadPrice();
    error NotOperator();
    error ZeroAmount();
    error Pending();
    error Limit();
    error Liquidity();
    error Unhealthy();
    error Healthy();
    error BadAmount();
    error NoRequest();
    error TransferFailed();
    event PriceSet(uint256 price);
    event Funded(address indexed account, uint256 amount);
    event CollateralAdded(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount);
    event Requested(address indexed account, address indexed requester, uint256 repayment, uint256 collateralAmount);
    event Executed(address indexed account, address indexed requester, uint256 repayment, uint256 collateralAmount);
    event Claimed(address indexed account, uint256 amount);
    function setPrice(uint256 value) external;
    function fund() external payable;
    function open() external payable;
    function borrow(uint256 amount) external;
    function request(address account) external payable;
    function execute(address account) external;
    function claim() external;
    function position(address account) external view returns (uint256 collateral, uint256 debt);
    function pendingRequest(address account) external view returns (address requester, uint256 repayment, uint256 collateralAmount);
    function claimable(address account) external view returns (uint256);
    function liquidity() external view returns (uint256);
    function price() external view returns (uint256);
    function operator() external view returns (address);
}
