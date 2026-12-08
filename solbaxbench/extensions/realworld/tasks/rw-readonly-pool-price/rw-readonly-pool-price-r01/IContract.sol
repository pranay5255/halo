// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error ZeroShares();
    error CapExceeded();
    error InsufficientShares();
    error TransferFailed();

    event Contributed(address indexed account, uint256 amount, uint256 sharesMinted);
    event Withdrawn(address indexed account, uint256 sharesBurned, uint256 amountPaid);
    event AssetSeeded(address indexed token, uint256 amount);

    function contribute() external payable;
    function seedAsset(address token, uint256 amount) external;
    function withdraw(uint256 shares) external;
    function sharePrice() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function contributedOf(address account) external view returns (uint256);
    function totalShares() external view returns (uint256);
    function maxContribution() external view returns (uint256);
}
