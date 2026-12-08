// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract AuricSigRelay is IContract {
    bytes32 private constant REQUEST_TYPEHASH = keccak256("Request(address from,address to,uint256 value,bytes data,uint256 nonce,uint256 deadline)");
    uint256 private constant TIER1_VOLUME = 1000 ether;
    uint256 private constant TIER2_VOLUME = 10000 ether;

    address private immutable adminAccount;
    mapping(address => bool) private relayers;
    mapping(address => uint256) private credited;
    mapping(address => uint256) private volume;
    mapping(address => uint256) private nonces;
    uint256 private feePotAmount;

    constructor() {
        adminAccount = msg.sender;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function isRelayer(address account) external view override returns (bool) {
        return relayers[account];
    }

    function balances(address account) external view override returns (uint256) {
        return credited[account];
    }

    function volumeOf(address account) external view override returns (uint256) {
        return volume[account];
    }

    function nonceOf(address account) external view override returns (uint256) {
        return nonces[account];
    }

    function feePot() external view override returns (uint256) {
        return feePotAmount;
    }

    function tierOf(address account) public view override returns (uint8) {
        uint256 v = volume[account];
        if (v >= TIER2_VOLUME) return 2;
        if (v >= TIER1_VOLUME) return 1;
        return 0;
    }

    function tierFeeBps(uint8 tier) external view override returns (uint256) {
        if (tier > 2) revert InvalidTier();
        return _feeBps(tier);
    }

    function requestDigest(Request calldata req) external view override returns (bytes32) {
        return _digest(req);
    }

    function deposit() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        credited[msg.sender] += msg.value;
        emit Deposited(msg.sender, msg.value);
    }

    function setRelayer(address account, bool allowed) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (account == address(0)) revert ZeroAddress();
        relayers[account] = allowed;
        emit RelayerUpdated(account, allowed);
    }

    function execute(Request calldata req, bytes calldata signature) external override returns (bool) {
        if (!relayers[msg.sender]) revert NotRelayer();
        if (req.from == address(0) || req.to == address(0)) revert ZeroAddress();
        if (block.timestamp > req.deadline) revert Expired();
        if (req.nonce != nonces[req.from]) revert InvalidNonce();
        if (signature.length != 96) revert InvalidSignature();
        (bytes32 r, bytes32 s, uint8 v) = abi.decode(signature, (bytes32, bytes32, uint8));
        if (v != 27 && v != 28) revert InvalidSignature();
        if (ecrecover(_digest(req), v, r, s) != req.from) revert InvalidSignature();
        return _perform(req);
    }

    function _perform(Request calldata req) private returns (bool) {
        uint8 oldTier = tierOf(req.from);
        uint256 fee = req.value * _feeBps(oldTier) / 10000;
        if (credited[req.from] < req.value + fee) revert InsufficientBalance();
        nonces[req.from] += 1;
        credited[req.from] -= req.value + fee;
        feePotAmount += fee;
        volume[req.from] += req.value;
        (bool ok, ) = req.to.call{value: req.value}(req.data);
        if (!ok) revert ActionFailed();
        uint8 newTier = tierOf(req.from);
        if (newTier != oldTier) emit TierChanged(req.from, newTier);
        emit Executed(req.from, msg.sender, req.to, req.value, fee, req.nonce);
        return true;
    }

    function _feeBps(uint8 tier) private pure returns (uint256) {
        if (tier == 0) return 30;
        if (tier == 1) return 20;
        return 10;
    }

    function _digest(Request calldata req) private view returns (bytes32) {
        return keccak256(abi.encode(REQUEST_TYPEHASH, req.from, req.to, req.value, keccak256(req.data), req.nonce, req.deadline, address(this), block.chainid));
    }
}
