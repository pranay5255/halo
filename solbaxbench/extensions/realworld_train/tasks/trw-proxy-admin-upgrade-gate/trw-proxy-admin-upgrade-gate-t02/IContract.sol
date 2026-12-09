// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error NotProposer();
    error NotAuthorized();
    error ZeroAddress();
    error UpgradePending();
    error NoPendingUpgrade();
    error UpgradeExpired();
    error ContractPaused();
    error VersionMismatch();
    error AlreadyInitialised();
    error InvalidSchedule();
    error NotInitialised();

    event UpgradeProposed(address indexed proposer, address indexed newImplementation, uint64 deadline);
    event UpgradeAccepted(address indexed implementation, uint256 indexed version);
    event VersionInitialised(uint256 indexed version);
    event PendingCancelled(address indexed implementation);
    event PauseChanged(bool paused);

    function proposeUpgrade(address newImplementation) external;
    function acceptUpgrade() external;
    function cancelPending() external;
    function initialize(uint256 version, uint256[2] calldata volumeTiers, uint256[3] calldata ratesBps) external;
    function feeFor(uint256 volume) external view returns (uint256);
    function setPaused(bool paused) external;
    function admin() external view returns (address);
    function proposer() external view returns (address);
    function pendingImplementation() external view returns (address);
    function pendingDeadline() external view returns (uint64);
    function currentImplementation() external view returns (address);
    function acceptedVersion() external view returns (uint256);
    function initialisedVersion() external view returns (uint256);
    function upgradeDelay() external view returns (uint64);
    function paused() external view returns (bool);
}
