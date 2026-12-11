// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error NotRelayer();
    error DomainNotConfigured();
    error DomainAlreadyConfigured();
    error CapReached();
    error ZeroCap();

    event RelayerUpdated(address indexed account, bool allowed);
    event SourceDomainAdded(uint256 indexed domain);
    event SourceDomainRemoved(uint256 indexed domain);
    event PerAccountCapUpdated(uint256 cap);
    event MessageRelayed(uint256 indexed sourceDomain, address indexed contributor, address indexed relayer, uint256 messageId, bytes payload);

    function admin() external view returns (address);
    function isRelayer(address account) external view returns (bool);
    function isSourceDomain(uint256 domain) external view returns (bool);
    function perAccountCap() external view returns (uint256);
    function contributionCount(address contributor) external view returns (uint256);
    function messageCount() external view returns (uint256);
    function setRelayer(address account, bool allowed) external;
    function addSourceDomain(uint256 domain) external;
    function removeSourceDomain(uint256 domain) external;
    function setPerAccountCap(uint256 cap) external;
    function relayMessage(uint256 sourceDomain, address contributor, bytes calldata payload) external;
}
