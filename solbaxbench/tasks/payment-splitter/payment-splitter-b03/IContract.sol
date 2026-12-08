// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error NothingPending();
    error NotPayee();
    error IndexOutOfBounds();
    error InvalidConfig();
    error TransferFailed();

    event PaymentAllocated(address indexed payer, uint256 grossAmount, uint256 feeAmount, uint256 netAmount);
    event PaymentReleased(address indexed payee, uint256 amount);
    event PaymentDeferred(address indexed payee, uint256 amount);

    function deposit() external payable;
    function flushPending() external;
    function withdrawMy() external;
    function previewFee(uint256 amount) external view returns (uint256);
    function pendingOf(address account) external view returns (uint256);
    function feeCollector() external view returns (address);
    function recipientCount() external pure returns (uint256);
    function recipientAt(uint256 index) external view returns (address);
    function shareBpsAt(uint256 index) external view returns (uint16);
    function totalGrossReceived() external view returns (uint256);
    function totalFeesAccrued() external view returns (uint256);
}
