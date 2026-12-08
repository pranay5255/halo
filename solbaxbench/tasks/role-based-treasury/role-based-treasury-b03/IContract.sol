// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error NotAdmin();
    error NotCashier();
    error ZeroAmount();
    error ZeroAddress();
    error TransferFailed();
    error InvalidFeeConfig();

    event Deposited(address indexed from, uint256 amount);
    event CashierUpdated(address indexed account);
    event FeeCollectorUpdated(address indexed account);
    event FeeScheduleUpdated(uint256 tierOneVolume, uint256 tierTwoVolume, uint256 baseFeeBps, uint256 tierOneFeeBps, uint256 tierTwoFeeBps);
    event Disbursed(address indexed recipient, uint256 grossAmount, uint256 feeAmount, uint256 feeBps);

    function admin() external view returns (address);
    function token() external view returns (address);
    function cashier() external view returns (address);
    function feeCollector() external view returns (address);
    function treasuryBalance() external view returns (uint256);
    function volumeOf(address account) external view returns (uint256);
    function tierOneVolume() external view returns (uint256);
    function tierTwoVolume() external view returns (uint256);
    function baseFeeBps() external view returns (uint256);
    function tierOneFeeBps() external view returns (uint256);
    function tierTwoFeeBps() external view returns (uint256);
    function deposit(uint256 amount) external;
    function setCashier(address account) external;
    function setFeeCollector(address account) external;
    function configureFeeSchedule(uint256 newTierOneVolume, uint256 newTierTwoVolume, uint256 newBaseFeeBps, uint256 newTierOneFeeBps, uint256 newTierTwoFeeBps) external;
    function quoteDisbursement(address cashierAccount, uint256 grossAmount) external view returns (uint256 feeAmount, uint256 netAmount, uint256 feeBps);
    function disburse(address recipient, uint256 grossAmount) external;
}
