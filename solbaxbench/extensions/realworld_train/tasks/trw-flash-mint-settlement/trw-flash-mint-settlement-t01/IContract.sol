// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IFlashLoanReceiver {
    function onFlashLoan(address account, uint256 amount, uint256 fee, bytes calldata data) external;
}

interface IContract {
    error ZeroAmount();
    error CapExceeded(uint256 requested, uint256 cap);
    error TransferFailed();
    error RepaymentFailed();

    event Deposited(address indexed account, uint256 amount);
    event FlashLoaned(address indexed account, uint256 amount, uint256 fee);

    function deposit(uint256 amount) external;
    function flashLoan(uint256 amount, bytes calldata data) external;
    function token() external view returns (address);
    function perAccountCap() external view returns (uint256);
    function feeBps() external view returns (uint256);
    function available() external view returns (uint256);
}
