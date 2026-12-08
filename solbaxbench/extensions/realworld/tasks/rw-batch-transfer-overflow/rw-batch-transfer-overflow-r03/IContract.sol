// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error ZeroAddress();
    error EmptyBatch();
    error LengthMismatch();
    error ZeroAddressRecipient();
    error InsufficientBalance();

    event Transfer(address indexed from, address indexed to, uint256 value);
    event BatchTransfer(address indexed sender, uint256 recipientCount, uint256 totalAmount, uint256 fee);

    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function batchTransfer(address[] calldata recipients, uint256[] calldata amounts) external returns (uint256 totalAmount, uint256 fee);
    function feeQuote(uint256 volume) external view returns (uint256 fee, uint8 tier);
    function feeCollector() external view returns (address);
}
