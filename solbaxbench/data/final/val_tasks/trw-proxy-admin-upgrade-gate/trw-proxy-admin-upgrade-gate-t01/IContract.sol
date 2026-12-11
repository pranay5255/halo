// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotProposer();
    error NotAcceptor();
    error BadVersion();
    error ZeroAddress();
    error NoPendingUpgrade();
    error AlreadyInitialised();
    error ZeroAmount();
    error ContributionCapExceeded();

    event Contributed(address indexed account, uint256 amount);
    event UpgradeProposed(address indexed implementation, uint64 indexed newVersion);
    event UpgradeAccepted(address indexed implementation, uint64 indexed version);
    event Initialised(uint64 indexed version);

    function contribute() external payable;
    function proposeUpgrade(address newImplementation, uint64 newVersion) external;
    function acceptUpgrade() external;
    function initialize(uint64 version_) external;
    function currentVersion() external view returns (uint64);
    function implementation() external view returns (address);
    function pendingImplementation() external view returns (address);
    function contributionCap() external view returns (uint256);
    function isInitialised(uint64 version_) external view returns (bool);
    function contributedBy(address account) external view returns (uint256);
}
