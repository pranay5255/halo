// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidConfiguration();
    error NotSigner();
    error InvalidPayment();
    error UnknownPayment();
    error AlreadyApproved();
    error AlreadyExecuted();
    error InsufficientApprovals();
    error TransferFailed();

    event Funded(address indexed sender, uint256 amount);
    event PaymentRequested(uint256 indexed id, address indexed requester, address indexed recipient, uint256 amount);
    event PaymentApproved(uint256 indexed id, address indexed signer, uint256 count);
    event PaymentExecuted(uint256 indexed id, address indexed recipient, uint256 amount);

    function fund() external payable;
    function isSigner(address account) external view returns (bool);
    function threshold() external view returns (uint256);
    function paymentCount() external view returns (uint256);
    function requestPayment(address payable to, uint256 amount) external returns (uint256);
    function approvePayment(uint256 id) external;
    function executePayment(uint256 id) external;
    function payment(uint256 id) external view returns (address recipient, uint256 amount, uint256 approvals, bool executed);
    function approved(uint256 id, address account) external view returns (bool);
}
