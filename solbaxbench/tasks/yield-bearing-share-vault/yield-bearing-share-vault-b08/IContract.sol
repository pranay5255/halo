// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error BadAddress();
    error BadPrice();
    error ZeroAmount();
    error ZeroValue();
    error InsufficientShares();
    error TransferFailed();
    error Busy();

    event Joined(address indexed account, bool isQuote, uint256 amount, uint256 shares);
    event Exited(address indexed account, uint256 shares, uint256 baseAmount, uint256 quoteAmount);

    function sharesOf(address account) external view returns (uint256);
    function totalShares() external view returns (uint256);
    function poolValue() external view returns (uint256);
    function join(bool isQuote, uint256 amount) external returns (uint256);
    function exit(uint256 shares) external returns (uint256 baseAmount, uint256 quoteAmount);
}
