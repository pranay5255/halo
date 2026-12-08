// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error AlreadyInitialized();
    error NotUpdater();
    error InvalidProof();
    error CapExceeded();
    error ZeroAmount();
    error ZeroRoot();
    error TransferFailed();

    event Initialized(bytes32 indexed root, address indexed updater);
    event RootUpdated(bytes32 indexed oldRoot, bytes32 indexed newRoot);
    event MessageDispatched(uint256 indexed messageId, address indexed sender, address indexed recipient, uint256 amount);

    function initialize(bytes32 root, address updater) external;
    function updateRoot(bytes32 newRoot) external;
    function submit(bytes32[] calldata proof, address recipient, uint256 amount) external returns (uint256 messageId);
    function root() external view returns (bytes32);
    function updater() external view returns (address);
    function capPerAccount() external view returns (uint256);
    function contributed(address account) external view returns (uint256);
    function messageCount() external view returns (uint256);
}
