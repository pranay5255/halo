// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidBeneficiary();
    error ZeroAmount();
    error AlreadyExists();
    error UnknownMilestone();
    error Unauthorized();
    error InvalidStatus();
    error TransferFailed();

    event Created(bytes32 indexed id, address indexed payer, address indexed beneficiary, uint256 amount);
    event Accepted(bytes32 indexed id);
    event Requested(bytes32 indexed id);
    event Paid(bytes32 indexed id, address indexed beneficiary, uint256 amount);

    function create(bytes32 id, address beneficiary) external payable;
    function accept(bytes32 id) external;
    function request(bytes32 id) external;
    function execute(bytes32 id) external;
    function milestone(bytes32 id) external view returns (address payer, address beneficiary, uint256 amount, uint8 status);
}
