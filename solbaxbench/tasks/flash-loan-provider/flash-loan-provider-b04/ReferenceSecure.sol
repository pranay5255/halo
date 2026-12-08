// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IFlashCallback} from "./IContract.sol";

contract AlderFlashStation is IContract {
    address private immutable administrator;
    address private currentOperator;
    uint256 private currentFee;
    bool private active;

    constructor() {
        administrator = msg.sender;
    }

    receive() external payable override {}

    function admin() external view override returns (address) { return administrator; }
    function operator() external view override returns (address) { return currentOperator; }
    function fee() external view override returns (uint256) { return currentFee; }

    function setOperator(address account) external override {
        if (msg.sender != administrator) revert Unauthorized();
        currentOperator = account;
        emit OperatorSet(account);
    }

    function setFee(uint256 amount) external override {
        if (msg.sender != administrator) revert Unauthorized();
        currentFee = amount;
        emit FeeSet(amount);
    }

    function fund() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        emit Funded(msg.sender, msg.value);
    }

    function loan(uint256 amount) external override {
        if (msg.sender != currentOperator) revert Unauthorized();
        if (amount == 0) revert ZeroAmount();
        if (active) revert LoanActive();
        uint256 beforeBalance = address(this).balance;
        if (amount > beforeBalance) revert InsufficientLiquidity();
        uint256 loanFee = currentFee;
        active = true;
        (bool ok,) = msg.sender.call{value: amount}(
            abi.encodeCall(IFlashCallback.onFlashLoan, (amount, loanFee))
        );
        if (!ok) revert CallbackFailed();
        if (address(this).balance < beforeBalance + loanFee) revert Underpaid();
        active = false;
        emit LoanCompleted(msg.sender, amount, loanFee);
    }
}
