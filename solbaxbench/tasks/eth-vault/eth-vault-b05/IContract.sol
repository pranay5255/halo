// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error NotOperator();
    error ZeroAmount();
    error PendingExists();
    error InsufficientCredit();
    error NoPending();
    error TransferFailed();

    event OperatorAppointed(address indexed account);
    event Deposited(address indexed account, uint256 amount);
    event WithdrawalRequested(address indexed account, uint256 amount);
    event WithdrawalCancelled(address indexed account, uint256 amount);
    event WithdrawalProcessed(address indexed account, uint256 amount);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function available(address account) external view returns (uint256);
    function pending(address account) external view returns (uint256);
    function appointOperator(address account) external;
    function deposit() external payable;
    function requestWithdrawal(uint256 amount) external;
    function cancelWithdrawal() external;
    function processWithdrawal(address payable account) external;
}
