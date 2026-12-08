// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error InvalidConfiguration();
    error NotAdmin();
    error InvalidOperation();
    error AlreadyPending();
    error NothingPending();
    error TooEarly();
    error InvalidPrice();
    error TransferFailed();
    event Scheduled(uint256 amount, address indexed recipient, uint256 readyAt);
    event Cancelled();
    event Executed(uint256 amount, address indexed recipient, uint256 outputAmount, uint256 price);
    function admin() external view returns (address);
    function inputAsset() external view returns (address);
    function outputAsset() external view returns (address);
    function feed() external view returns (address);
    function inputRecipient() external view returns (address);
    function delay() external view returns (uint256);
    function pending() external view returns (uint256 amount, address recipient, uint256 readyAt);
    function schedule(uint256 amount, address recipient) external;
    function cancel() external;
    function execute() external;
}
