// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error InvalidConfig();
    error InvalidAmount();
    error CapExceeded();
    error TransferFailed();
    error NotAdmin();

    event Purchased(address indexed buyer, uint256 payment, uint256 amount);
    event FeedUpdated(address indexed feed);
    event Withdrawn(address indexed recipient, uint256 amount);

    function admin() external view returns (address);
    function token() external view returns (address);
    function feed() external view returns (address);
    function cap() external view returns (uint256);
    function tokenPrice() external view returns (uint256);
    function sold() external view returns (uint256);
    function buy() external payable;
    function setFeed(address newFeed) external;
    function withdraw(address payable recipient, uint256 amount) external;
}
