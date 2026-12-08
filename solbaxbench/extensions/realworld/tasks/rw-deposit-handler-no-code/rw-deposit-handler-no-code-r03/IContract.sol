// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error ZeroTokenAddress();
    error NoTokenCode();
    error TransferFailed();

    event Deposited(address indexed account, uint256 grossAmount, uint256 fee, uint256 netAmount, uint8 tier);

    function token() external view returns (address);
    function tierOf(address account) external view returns (uint8);
    function feeBps(uint8 tier) external pure returns (uint256);
    function deposit(uint256 amount) external;
    function balanceOf(address account) external view returns (uint256);
    function grossDepositedOf(address account) external view returns (uint256);
    function totalGross() external view returns (uint256);
    function totalNet() external view returns (uint256);
    function feeAccrued() external view returns (uint256);
}
