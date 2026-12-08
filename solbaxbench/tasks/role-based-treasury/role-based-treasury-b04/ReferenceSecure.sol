// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20Dispatch} from "./IContract.sol";

contract MarigoldTokenDispatch is IContract {
    address private immutable administrator;
    address private immutable asset;
    address private currentOperator;
    uint256 private remaining;

    constructor(address token_) {
        if (token_.code.length == 0) revert InvalidToken();
        administrator = msg.sender;
        asset = token_;
    }

    function admin() external view override returns (address) { return administrator; }
    function token() external view override returns (address) { return asset; }
    function operator() external view override returns (address) { return currentOperator; }
    function allowance() external view override returns (uint256) { return remaining; }

    function setOperator(address account) external override {
        if (msg.sender != administrator) revert Unauthorized();
        currentOperator = account;
        emit OperatorSet(account);
    }

    function setAllowance(uint256 amount) external override {
        if (msg.sender != administrator) revert Unauthorized();
        remaining = amount;
        emit AllowanceSet(amount);
    }

    function disburse(address recipient, uint256 amount) external override {
        if (msg.sender != currentOperator || currentOperator == address(0)) revert Unauthorized();
        if (recipient == address(0)) revert InvalidRecipient();
        if (amount == 0) revert ZeroAmount();
        if (amount > remaining) revert InsufficientAllowance();
        remaining -= amount;
        (bool ok, bytes memory data) = asset.call(abi.encodeCall(IERC20Dispatch.transfer, (recipient, amount)));
        if (!ok || keccak256(data) != keccak256(abi.encode(true))) revert TransferFailed();
        emit Disbursed(recipient, amount);
    }
}
