// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error NotAttestor();
    error ZeroAmount();
    error ZeroAddress();
    error DomainNotEnabled();
    error DuplicateNonce();
    error MilestoneAlreadyBound();
    error MilestoneNotMet();
    error InsufficientFunds();
    error TransferFailed();

    event SourceDomainUpdated(uint32 indexed domain, bool enabled);
    event AttestorUpdated(address indexed attestor);
    event Deposited(address indexed from, uint256 amount);
    event MessageAccepted(uint32 indexed sourceDomain, bytes32 indexed milestoneId, address indexed recipient, uint256 amount, uint256 nonce);
    event MilestoneRecorded(bytes32 indexed milestoneId, address indexed attestor);
    event Released(bytes32 indexed milestoneId, address indexed recipient, uint256 amount);

    function admin() external view returns (address);
    function attestor() external view returns (address);
    function isSourceDomainEnabled(uint32 domain) external view returns (bool);
    function isNonceUsed(uint256 nonce) external view returns (bool);
    function isMilestoneMet(bytes32 milestoneId) external view returns (bool);
    function escrowBalance() external view returns (uint256);
    function setSourceDomain(uint32 domain, bool enabled) external;
    function setAttestor(address account) external;
    function deposit() external payable;
    function relayMessage(uint32 sourceDomain, bytes32 milestoneId, address recipient, uint256 amount, uint256 nonce) external;
    function recordMilestone(bytes32 milestoneId) external;
    function releaseMilestone(bytes32 milestoneId, address payable recipient, uint256 amount) external;
}
