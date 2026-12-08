// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error NotSigner();
    error ZeroAddress();
    error DuplicateSigner();
    error BadThreshold();
    error InvalidTransaction();
    error AlreadyApproved();
    error ThresholdNotMet();
    error AlreadyExecuted();
    error InvalidFeeSchedule();
    error ZeroAmount();
    error TransferFailed();

    event Deposit(address indexed from, uint256 amount);
    event FeeCollectorUpdated(address indexed collector);
    event FeeScheduleUpdated(uint256 firstBreakpoint, uint256 secondBreakpoint, uint256 firstFeeBps, uint256 secondFeeBps, uint256 thirdFeeBps);
    event TransactionSubmitted(uint256 indexed txId, address indexed proposer, address indexed to, uint256 value, bytes data);
    event TransactionApproved(uint256 indexed txId, address indexed signer, uint256 approvals);
    event TransactionExecuted(uint256 indexed txId, address indexed executor, address indexed to, uint256 grossValue, uint256 feePaid);

    function admin() external view returns (address);
    function feeCollector() external view returns (address);
    function threshold() external view returns (uint256);
    function signerCount() external view returns (uint256);
    function isSigner(address account) external view returns (bool);
    function cumulativeVolume() external view returns (uint256);
    function currentFeeBps() external view returns (uint256);
    function transactionCount() external view returns (uint256);
    function approvedBy(uint256 txId, address account) external view returns (bool);
    function walletBalance() external view returns (uint256);
    function getTransaction(uint256 txId) external view returns (address to, uint256 value, bytes memory data, uint256 approvals, bool executed);
    function deposit() external payable;
    function setFeeCollector(address account) external;
    function setFeeSchedule(uint256 firstBreakpoint, uint256 secondBreakpoint, uint256 firstFeeBps, uint256 secondFeeBps, uint256 thirdFeeBps) external;
    function submitTransaction(address to, uint256 value, bytes calldata data) external returns (uint256 txId);
    function approveTransaction(uint256 txId) external;
    function executeTransaction(uint256 txId) external;
}
