// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IFlashDeskBorrower} from "./IContract.sol";

contract MarshlightFlashDesk is IContract {
    address private immutable deskAdmin;
    address private deskOperator;
    uint256 private immutable deskFee;
    bool private active;

    constructor(address operator_, uint256 feeBps_) {
        if (operator_ == address(0)) revert InvalidAddress();
        if (feeBps_ > 10000) revert InvalidFee();
        deskAdmin = msg.sender;
        deskOperator = operator_;
        deskFee = feeBps_;
    }

    modifier available() {
        if (active) revert Locked();
        _;
    }

    function admin() external view override returns (address) { return deskAdmin; }
    function operator() external view override returns (address) { return deskOperator; }
    function feeBps() external view override returns (uint256) { return deskFee; }

    function setOperator(address newOperator) external override available {
        if (msg.sender != deskAdmin) revert Unauthorized();
        if (newOperator == address(0)) revert InvalidAddress();
        address old = deskOperator;
        deskOperator = newOperator;
        emit OperatorChanged(old, newOperator);
    }

    function fund() external payable override available {
        if (msg.sender != deskAdmin) revert Unauthorized();
        if (msg.value == 0) revert ZeroAmount();
        emit Funded(msg.sender, msg.value);
    }

    function withdraw(address payable recipient, uint256 amount) external override available {
        if (msg.sender != deskAdmin) revert Unauthorized();
        if (recipient == address(0)) revert InvalidAddress();
        if (amount == 0) revert ZeroAmount();
        if (amount > address(this).balance) revert InsufficientLiquidity();
        active = true;
        (bool ok,) = recipient.call{value: amount}("");
        if (!ok) revert TransferFailed();
        active = false;
        emit Withdrawn(recipient, amount);
    }

    function lend(address borrower, uint256 amount, bytes calldata data) external override available {
        if (msg.sender != deskOperator) revert Unauthorized();
        if (borrower.code.length == 0) revert InvalidAddress();
        if (amount == 0) revert ZeroAmount();
        uint256 balanceBefore = address(this).balance;
        if (amount > balanceBefore) revert InsufficientLiquidity();
        uint256 fee = amount * deskFee / 10000;
        active = true;
        (bool ok,) = borrower.call{value: amount}(abi.encodeCall(IFlashDeskBorrower.onFlashLoan, (msg.sender, amount, fee, data)));
        if (!ok) revert CallbackFailed();
        if (address(this).balance < balanceBefore + fee) revert NotRepaid();
        active = false;
        emit LoanCompleted(borrower, amount, fee);
    }

    receive() external payable override {
        if (!active) revert NotLoan();
    }
}
