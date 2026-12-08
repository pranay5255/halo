// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error InvalidConfig();
    error NotSigner();
    error ZeroAmount();
    error UnknownProposal();
    error AlreadyExecuted();
    error AlreadyApproved();
    error InsufficientApprovals();
    error InvalidPrice();
    error OutputTooSmall();
    error TokenTransferFailed();
    event Proposed(uint256 indexed id, address indexed proposer, uint256 amount, uint256 minOutput);
    event Approved(uint256 indexed id, address indexed signer, uint256 count);
    event Executed(uint256 indexed id, uint256 amount, uint256 output);
    function isSigner(address account) external view returns (bool);
    function threshold() external view returns (uint256);
    function inputToken() external view returns (address);
    function outputToken() external view returns (address);
    function feed() external view returns (address);
    function venue() external view returns (address);
    function proposalCount() external view returns (uint256);
    function proposal(uint256 id) external view returns (uint256 amount, uint256 minOutput, uint256 approvals, bool executed);
    function approved(uint256 id, address account) external view returns (bool);
    function propose(uint256 amount, uint256 minOutput) external returns (uint256 id);
    function approve(uint256 id) external;
    function execute(uint256 id) external;
}
