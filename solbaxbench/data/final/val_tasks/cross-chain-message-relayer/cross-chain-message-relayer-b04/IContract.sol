// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error NotRelayer();
    error UnknownSourceDomain();
    error MessageAlreadyRequested();
    error MessageAlreadyExecuted();
    error MessageNotRequested();
    error TimelockNotElapsed();

    event RelayerUpdated(address indexed relayer);
    event SourceDomainConfigured(uint256 indexed sourceDomain, bool enabled);
    event MessageRequested(bytes32 indexed id, uint256 indexed sourceDomain, uint256 nonce, bytes payload, uint256 unlockAt);
    event MessageExecuted(bytes32 indexed id, uint256 indexed sourceDomain, uint256 nonce, bytes payload, address executor);

    function admin() external view returns (address);
    function relayer() external view returns (address);
    function timelockDelay() external view returns (uint256);
    function isSourceDomain(uint256 sourceDomain) external view returns (bool);
    function pendingUnlockAt(bytes32 id) external view returns (uint256);
    function isExecuted(bytes32 id) external view returns (bool);
    function setRelayer(address account) external;
    function setSourceDomain(uint256 sourceDomain, bool enabled) external;
    function requestMessage(uint256 sourceDomain, uint256 nonce, bytes calldata payload) external returns (bytes32 id);
    function executeMessage(uint256 sourceDomain, uint256 nonce, bytes calldata payload) external;
}
