// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error ZeroAddress();
    error ZeroAmount();
    error NotAdmin();
    error NotOperator();
    error InsufficientShares();
    error InsufficientLiquidity();
    error TransferFailed();

    event OperatorSet(address indexed previousOperator, address indexed newOperator);
    event InterestAccrued(address indexed operator, uint256 amount, uint256 totalAssets);
    event Deposit(address indexed account, uint256 assets, uint256 shares);
    event Withdraw(address indexed account, uint256 shares, uint256 assets);
    event Borrow(address indexed account, uint256 assets, uint256 debtShares);
    event Repay(address indexed account, uint256 debtShares, uint256 assets);

    function asset() external view returns (IERC20);
    function admin() external view returns (address);
    function operator() external view returns (address);
    function totalAssets() external view returns (uint256);
    function totalShares() external view returns (uint256);
    function totalDebtAssets() external view returns (uint256);
    function totalDebtShares() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function debtSharesOf(address account) external view returns (uint256);
    function previewDeposit(uint256 assets) external view returns (uint256);
    function previewWithdraw(uint256 shares) external view returns (uint256);
    function previewBorrow(uint256 assets) external view returns (uint256);
    function previewRepay(uint256 debtShares) external view returns (uint256);

    function setOperator(address newOperator) external;
    function accrueInterest(uint256 amount) external;
    function deposit(uint256 assets) external returns (uint256 shares);
    function withdraw(uint256 shares) external returns (uint256 assets);
    function borrow(uint256 assets) external returns (uint256 debtShares);
    function repay(uint256 debtShares) external returns (uint256 assets);
}
