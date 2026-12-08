// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error AlreadyInitialized();
    error Unauthorized();
    error ZeroRoot();
    error ZeroUpdater();
    error NotUpdater();
    error NoPendingUpdate();
    error DelayNotElapsed();
    error ZeroAmount();
    error ValueMismatch();
    error LeafAlreadyClaimed();
    error InvalidProof();
    error TransferFailed();

    event Initialized(bytes32 indexed root, address indexed updater);
    event RootUpdateRequested(bytes32 indexed newRoot, uint256 eta);
    event RootActivated(bytes32 indexed root);
    event MessageDispatched(bytes32 indexed leaf, address indexed recipient, uint256 amount);

    function initialize(bytes32 root, address updater) external;
    function requestRootUpdate(bytes32 newRoot) external;
    function executeRootUpdate() external;
    function submitMessage(bytes32 leaf, bytes32[] calldata proof, address recipient, uint256 amount) external payable;
    function root() external view returns (bytes32);
    function updater() external view returns (address);
    function pendingRoot() external view returns (bytes32);
    function pendingEta() external view returns (uint256);
    function isClaimed(bytes32 leaf) external view returns (bool);
    function delay() external view returns (uint256);
}
