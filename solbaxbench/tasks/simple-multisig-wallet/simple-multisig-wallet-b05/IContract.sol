// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidConfiguration();
    error NotAdmin();
    error NotOperator();
    error NotSigner();
    error InvalidProposal();
    error UnknownProposal();
    error AlreadyExecuted();
    error AlreadyApproved();
    error InsufficientApprovals();
    error TransferFailed();

    event OperatorSet(address indexed account);
    event Funded(address indexed sender, uint256 amount);
    event Proposed(uint256 indexed id, address indexed to, uint256 amount);
    event Approved(uint256 indexed id, address indexed signer, uint256 count);
    event Executed(uint256 indexed id);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function threshold() external view returns (uint256);
    function isSigner(address account) external view returns (bool);
    function proposalCount() external view returns (uint256);
    function setOperator(address account) external;
    function fund() external payable;
    function propose(address payable to, uint256 amount) external returns (uint256);
    function approve(uint256 id) external;
    function execute(uint256 id) external;
    function proposal(uint256 id) external view returns (address to, uint256 amount, uint256 approvals, bool executed);
    function hasApproved(uint256 id, address account) external view returns (bool);
}
