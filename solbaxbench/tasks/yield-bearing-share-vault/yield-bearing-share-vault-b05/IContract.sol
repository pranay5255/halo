// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAddress();
    error Unauthorized();
    error ZeroAmount();
    error ZeroShares();
    error EmptyPool();
    error InsufficientBalance();
    error TransferFailed();
    error Busy();

    event OperatorChanged(address indexed previousOperator, address indexed newOperator);
    event YieldAdded(address indexed operator, uint256 assets);
    event Staked(address indexed account, uint256 assets, uint256 shares);
    event Taken(address indexed account, uint256 assets, uint256 shares);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function totalShares() external view returns (uint256);
    function sharesOf(address account) external view returns (uint256);
    function totalAssets() external view returns (uint256);
    function setOperator(address next) external;
    function contribute() external payable;
    function stake() external payable;
    function take(uint256 assets) external;
}
