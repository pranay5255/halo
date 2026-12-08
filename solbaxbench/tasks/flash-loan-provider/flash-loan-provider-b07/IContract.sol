// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function price() external view returns (uint256);
}

interface IFlashCallback {
    function onFlashConvert(uint256 amount, uint256 repayment) external;
}

interface IContract {
    error InvalidAddress();
    error ZeroAmount();
    error InvalidPrice();
    error Busy();
    error InsufficientLiquidity();
    error TransferFailed();
    error Underpaid();
    event ConvertedLoan(address indexed borrower, uint256 amount, uint256 repayment);
    function quote(uint256 amount) external view returns (uint256);
    function flashConvert(uint256 amount) external;
}
