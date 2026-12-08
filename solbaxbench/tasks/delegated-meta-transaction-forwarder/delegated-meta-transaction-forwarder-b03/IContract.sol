// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    struct Request {
        address from;
        address to;
        uint256 value;
        bytes data;
        uint256 nonce;
        uint256 deadline;
    }

    error NotAdmin();
    error NotRelayer();
    error ZeroAddress();
    error ZeroAmount();
    error Expired();
    error InvalidNonce();
    error InvalidSignature();
    error InsufficientBalance();
    error ActionFailed();
    error InvalidTier();

    event Deposited(address indexed account, uint256 amount);
    event RelayerUpdated(address indexed account, bool allowed);
    event Executed(address indexed from, address indexed relayer, address indexed to, uint256 value, uint256 fee, uint256 nonce);
    event TierChanged(address indexed account, uint8 newTier);

    function admin() external view returns (address);
    function isRelayer(address account) external view returns (bool);
    function balances(address account) external view returns (uint256);
    function volumeOf(address account) external view returns (uint256);
    function nonceOf(address account) external view returns (uint256);
    function feePot() external view returns (uint256);
    function tierOf(address account) external view returns (uint8);
    function tierFeeBps(uint8 tier) external view returns (uint256);
    function requestDigest(Request calldata req) external view returns (bytes32);
    function deposit() external payable;
    function setRelayer(address account, bool allowed) external;
    function execute(Request calldata req, bytes calldata signature) external returns (bool);
}
