// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error NotAdmin();
    error NotDispatcher();
    error ZeroAddress();
    error EmptyBatch();
    error LengthMismatch();
    error ZeroAmount();
    error TokenTransferFailed();

    event DispatcherUpdated(address indexed previousDispatcher, address indexed newDispatcher);
    event Disbursement(bytes32 indexed batchId, address indexed recipient, uint256 amount);
    event BatchDisbursed(address indexed caller, bytes32 indexed batchId, uint256 count, uint256 totalAmount);

    function setDispatcher(address newDispatcher) external;
    function batchDisburse(address[] calldata recipients, uint256[] calldata amounts, bytes32 batchId)
        external
        returns (uint256 totalAmount);
    function token() external view returns (address);
    function admin() external view returns (address);
    function dispatcher() external view returns (address);
    function spentTotal() external view returns (uint256);
}
