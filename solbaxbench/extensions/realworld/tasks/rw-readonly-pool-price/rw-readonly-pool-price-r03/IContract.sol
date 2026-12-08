// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error ZeroShares();
    error InsufficientShares();
    error TransferFailed();
    error TokenTransferFailed();

    event Deposited(address indexed user, uint256 shares, uint256 ethAmount, uint256 tokenAmount);
    event Withdrawn(address indexed user, uint256 shares, uint256 ethPaid, uint256 fee, uint256 tokenAmount);

    function deposit(uint256 tokenAmount) external payable;
    function withdraw(uint256 shares) external;
    function sharePrice() external view returns (uint256);
    function tierOf(address account) external view returns (uint8);
    function volumeOf(address account) external view returns (uint256);
    function reserveEth() external view returns (uint256);
    function reserveToken() external view returns (uint256);
    function totalShares() external view returns (uint256);
    function sharesOf(address account) external view returns (uint256);
    function token() external view returns (address);
}
