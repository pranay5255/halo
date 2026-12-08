// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error BadConfiguration();
    error NotSigner();
    error BadRecipient();
    error UnknownRequest();
    error AlreadyExecuted();
    error InvalidSignature();
    error DuplicateApproval();
    error InsufficientApprovals();
    error TransferFailed();
    event Proposed(uint256 indexed id, address indexed proposer, address indexed recipient, uint256 amount);
    event Approved(uint256 indexed id, address indexed signer, uint256 count);
    event Executed(uint256 indexed id, address indexed recipient, uint256 amount);
    function signer(address account) external view returns (bool);
    function threshold() external view returns (uint256);
    function nextId() external view returns (uint256);
    function fund() external payable;
    function propose(address payable recipient, uint256 amount) external returns (uint256 id);
    function request(uint256 id) external view returns (address recipient, uint256 amount, uint256 count, bool executed);
    function approvalDigest(uint256 id) external view returns (bytes32);
    function approve(uint256 id, uint8 v, bytes32 r, bytes32 s) external;
    function approved(uint256 id, address account) external view returns (bool);
    function execute(uint256 id) external;
}
