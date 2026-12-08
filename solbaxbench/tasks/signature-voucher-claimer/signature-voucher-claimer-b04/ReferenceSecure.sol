// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract WillowVoucherAllocation is IContract {
    address private immutable adminAccount;
    address private operatorAccount;
    address private immutable signerAccount;
    address private immutable tokenAccount;
    uint256 private immutable allocationCeiling;
    uint256 private allocationLimit;
    uint256 private totalPaid;
    mapping(bytes32 => bool) private consumed;

    constructor(address token_, address operator_, address signer_, uint256 ceiling_) {
        if (token_ == address(0) || operator_ == address(0) || signer_ == address(0)) revert ZeroAddress();
        adminAccount = msg.sender;
        tokenAccount = token_;
        operatorAccount = operator_;
        signerAccount = signer_;
        allocationCeiling = ceiling_;
    }

    function admin() external view override returns (address) { return adminAccount; }
    function operator() external view override returns (address) { return operatorAccount; }
    function signer() external view override returns (address) { return signerAccount; }
    function token() external view override returns (address) { return tokenAccount; }
    function ceiling() external view override returns (uint256) { return allocationCeiling; }
    function limit() external view override returns (uint256) { return allocationLimit; }
    function paid() external view override returns (uint256) { return totalPaid; }
    function used(bytes32 id) external view override returns (bool) { return consumed[id]; }

    function setOperator(address next) external override {
        if (msg.sender != adminAccount) revert Unauthorized();
        if (next == address(0)) revert ZeroAddress();
        operatorAccount = next;
        emit OperatorSet(next);
    }

    function setLimit(uint256 next) external override {
        if (msg.sender != operatorAccount) revert Unauthorized();
        if (next < totalPaid || next > allocationCeiling) revert BadLimit();
        allocationLimit = next;
        emit LimitSet(next);
    }

    function redeem(address recipient, uint256 amount, bytes32 id, uint256 deadline, uint8 v, bytes32 r, bytes32 s) external override {
        if (recipient == address(0)) revert ZeroAddress();
        if (amount == 0) revert BadAmount();
        if (block.timestamp > deadline) revert Expired();
        if (consumed[id]) revert Used();
        if ((v != 27 && v != 28) || uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) revert InvalidSignature();
        bytes32 digest = keccak256(abi.encode(block.chainid, address(this), recipient, amount, id, deadline));
        bytes32 message = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        address recovered = ecrecover(message, v, r, s);
        if (recovered == address(0) || recovered != signerAccount) revert InvalidSignature();
        if (amount > allocationLimit - totalPaid) revert LimitExceeded();
        consumed[id] = true;
        totalPaid += amount;
        if (!IERC20(tokenAccount).transfer(recipient, amount)) revert TransferFailed();
        emit Redeemed(recipient, amount, id);
    }
}
