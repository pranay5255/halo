// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error EmptyBatch();
    error ZeroEntryAmount(uint256 index);
    error IncorrectValue();
    error NothingToWithdraw();
    error TransferFailed();
    error NotRecipient(address account);
    error IndexOutOfBounds();

    event BatchRecorded(address indexed payer, uint256 entryCount, uint256 totalAmount);
    event Withdrawal(address indexed recipient, uint256 amount);

    function recordBatch(uint256[] calldata entryAmounts) external payable;
    function withdraw() external;
    function releaseSelected(address[] calldata recipients) external;
    function pendingOf(address recipient) external view returns (uint256);
    function totalPending() external view returns (uint256);
    function recipientCount() external view returns (uint256);
    function recipientAt(uint256 index) external view returns (address);
    function shareBpsAt(uint256 index) external view returns (uint256);
    function isRecipient(address account) external view returns (bool);
    function batchPreview(uint256[] calldata entryAmounts) external pure returns (uint256 totalAmount);
}
