// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20Token {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error InvalidAddress();
    error InvalidPrice();
    error ZeroAmount();
    error UnsupportedAsset();
    error ZeroValue();
    error InsufficientShares();
    error InsufficientLiquidity();
    error TransferFailed();
    error Busy();
    event Joined(address indexed account, address indexed asset, uint256 amount, uint256 shares);
    event Exited(address indexed account, address indexed asset, uint256 amount, uint256 shares);
    function join(address asset, uint256 amount) external;
    function exit(address asset, uint256 shares) external;
    function sharesOf(address account) external view returns (uint256);
    function totalShares() external view returns (uint256);
    function totalValue() external view returns (uint256);
}
