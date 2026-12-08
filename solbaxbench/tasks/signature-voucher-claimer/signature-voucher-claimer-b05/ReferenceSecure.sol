// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract ThistleVoucherDesk is IContract {
    address private immutable adminAccount;
    address private immutable tokenAddress;
    uint256 private immutable allocationLimit;
    address private operatorAccount;
    address private signerAccount;
    uint256 private totalDistributed;
    mapping(address => mapping(uint256 => bool)) private consumed;
    uint256 private constant HALF_ORDER = 0x7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a0;

    constructor(address token_, address signer_, uint256 limit_) {
        if (token_ == address(0) || signer_ == address(0)) revert InvalidAddress();
        if (limit_ == 0) revert InvalidAmount();
        adminAccount = msg.sender;
        tokenAddress = token_;
        signerAccount = signer_;
        allocationLimit = limit_;
    }

    function admin() external view override returns (address) { return adminAccount; }
    function operator() external view override returns (address) { return operatorAccount; }
    function signer() external view override returns (address) { return signerAccount; }
    function token() external view override returns (address) { return tokenAddress; }
    function limit() external view override returns (uint256) { return allocationLimit; }
    function distributed() external view override returns (uint256) { return totalDistributed; }
    function used(address account, uint256 nonce) external view override returns (bool) { return consumed[account][nonce]; }

    function setOperator(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        operatorAccount = account;
        emit OperatorSet(account);
    }

    function setSigner(address account) external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        if (account == address(0)) revert InvalidAddress();
        signerAccount = account;
        emit SignerSet(account);
    }

    function claim(uint256 amount, uint256 nonce, uint256 deadline, uint8 v, bytes32 r, bytes32 s) external override {
        if (amount == 0) revert InvalidAmount();
        if (block.timestamp > deadline) revert Expired();
        if (consumed[msg.sender][nonce]) revert Used();
        if (amount > allocationLimit - totalDistributed) revert LimitExceeded();
        bytes32 payload = keccak256(abi.encode(block.chainid, address(this), msg.sender, amount, nonce, deadline));
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", payload));
        if ((v != 27 && v != 28) || uint256(s) > HALF_ORDER || ecrecover(digest, v, r, s) != signerAccount) revert InvalidSignature();
        consumed[msg.sender][nonce] = true;
        totalDistributed += amount;
        if (!IERC20(tokenAddress).transfer(msg.sender, amount)) revert TransferFailed();
        emit Claimed(msg.sender, nonce, amount);
    }
}
