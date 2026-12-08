// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAddress();
    error Unauthorized();
    error ZeroAmount();
    error EmptyPool();
    error InsufficientShares();
    error PaymentFailed();
    event OperatorSet(address indexed operator);
    event Joined(address indexed account, uint256 assets, uint256 shares);
    event YieldAdded(address indexed operator, uint256 assets);
    event Redeemed(address indexed account, uint256 shares, uint256 assets);
    function admin() external view returns (address);
    function operator() external view returns (address);
    function sharesOf(address account) external view returns (uint256);
    function totalShares() external view returns (uint256);
    function assets() external view returns (uint256);
    function setOperator(address next) external;
    function join() external payable;
    function addYield() external payable;
    function redeem(uint256 shares) external;
}
