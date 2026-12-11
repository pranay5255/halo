// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAddress();
    error NotAdmin();
    error NotProposer();
    error NotGuardian();
    error InvalidVersion();
    error UpgradePending();
    error NothingPending();
    error DelayNotServed();
    error VersionMismatch();
    error AlreadyInitialized();
    error InvalidRates();
    error EnforcedPause();
    error AlreadyPaused();
    error NotPaused();
    error ZeroAmount();
    error TransferFailed();

    event UpgradeProposed(address indexed implementation, uint64 indexed version);
    event UpgradeAccepted(address indexed implementation, uint64 indexed version);
    event VersionInitialized(uint64 indexed version, uint256[3] rates);
    event Paused(address indexed account);
    event Unpaused(address indexed account);
    event Routed(address indexed account, uint256 amount, uint256 fee, uint256 band);

    function proposeUpgrade(address newImplementation, uint64 newVersion) external;
    function acceptUpgrade() external;
    function initialize(uint64 version, uint256[3] memory rates) external;
    function pause() external;
    function unpause() external;
    function route() external payable;

    function admin() external view returns (address);
    function proposer() external view returns (address);
    function guardian() external view returns (address);
    function sink() external view returns (address);
    function currentImplementation() external view returns (address);
    function pendingImplementation() external view returns (address);
    function pendingVersion() external view returns (uint64);
    function currentVersion() external view returns (uint64);
    function delay() external view returns (uint64);
    function paused() external view returns (bool);
    function routedVolume() external view returns (uint256);
    function collectedFees() external view returns (uint256);
    function isInitialized(uint64 version) external view returns (bool);
    function tierRates() external view returns (uint256[3] memory);
    function rateFor(uint256 volume) external view returns (uint256 band, uint256 rateBps);
}
