// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotOwner();
    error NotEntryPoint();
    error NotGuardian();
    error ZeroAddress();
    error ZeroAmount();
    error ZeroDelay();
    error InvalidExpiry();
    error KeyAlreadyRegistered();
    error KeyNotActive();
    error KeyExpired();
    error TargetNotAllowed();
    error NonceAlreadyUsed();
    error SpendLimitExceeded();
    error InsufficientFunds();
    error InvalidSignature();
    error TargetCallFailed();
    error FeeTransferFailed();
    error OpenSessionBudget();
    error NoRecoveryPending();
    error RecoveryNotReady();

    event Funded(address indexed from, uint256 amount);
    event SessionKeyRegistered(address indexed key, address indexed target, uint64 expiry, uint256 spendLimit);
    event SessionKeyRevoked(address indexed key);
    event SessionCallExecuted(
        address indexed key,
        uint256 indexed nonce,
        address indexed target,
        uint256 value,
        uint256 fee,
        uint8 tier
    );
    event RecoveryRequested(address indexed newOwner, uint64 executableAt);
    event RecoveryCancelled(address indexed newOwner);
    event OwnerRecovered(address indexed previousOwner, address indexed newOwner);

    function owner() external view returns (address);
    function entryPoint() external view returns (address);
    function guardian() external view returns (address);
    function feeRecipient() external view returns (address);
    function recoveryDelay() external view returns (uint64);
    function totalVolume() external view returns (uint256);
    function volumeTier() external view returns (uint8);
    function quoteFee(uint256 value) external view returns (uint256 fee, uint8 tier);
    function sessionKey(address key)
        external
        view
        returns (
            bool registered,
            bool enabled,
            address target,
            uint64 expiry,
            uint256 spendLimit,
            uint256 spent
        );
    function isNonceUsed(address key, uint256 nonce) external view returns (bool);
    function hasOpenSessionBudget() external view returns (bool);
    function pendingRecovery() external view returns (address newOwner, uint64 executableAt);
    function sessionCallDigest(
        address key,
        uint256 nonce,
        address target,
        uint256 value,
        bytes calldata data
    ) external view returns (bytes32);

    function fund() external payable;
    function registerSessionKey(
        address key,
        address target,
        uint64 expiry,
        uint256 spendLimit
    ) external;
    function revokeSessionKey(address key) external;
    function executeSessionCall(
        address key,
        uint256 nonce,
        address target,
        uint256 value,
        bytes calldata data,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;
    function requestOwnerRecovery(address newOwner) external;
    function cancelOwnerRecovery() external;
    function completeOwnerRecovery() external;
}
