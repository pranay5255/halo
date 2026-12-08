// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IPoolToken {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error Unauthorized();
    error InvalidAddress();
    error InvalidAmount();
    error TransferFailed();
    error Busy();
    event OperatorSet(address indexed operator);
    event Provided(address indexed account, uint256 ethAmount, uint256 tokenAmount, uint256 shares);
    event Removed(address indexed account, uint256 ethAmount, uint256 tokenAmount, uint256 shares);
    event Swapped(address indexed operator, uint256 ethAmount, uint256 tokenAmount);
    function admin() external view returns (address);
    function operator() external view returns (address);
    function token() external view returns (address);
    function reserves() external view returns (uint256 ethReserve, uint256 tokenReserve);
    function totalShares() external view returns (uint256);
    function sharesOf(address account) external view returns (uint256);
    function setOperator(address next) external;
    function provide(uint256 tokenAmount) external payable;
    function remove(uint256 shares) external;
    function swapToToken(uint256 minOut) external payable;
}
