// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract SlateMarginDesk is IContract {
    address private immutable administrator;
    address private currentOperator;
    mapping(address => uint256) private margins;
    mapping(address => uint256) private debts;
    uint256 private proceeds;

    constructor(address initialOperator) {
        if (initialOperator == address(0)) revert ZeroAddress();
        administrator = msg.sender;
        currentOperator = initialOperator;
    }

    function admin() external view override returns (address) { return administrator; }
    function operator() external view override returns (address) { return currentOperator; }
    function position(address account) external view override returns (uint256 collateral, uint256 debt) {
        return (margins[account], debts[account]);
    }
    function settledFunds() external view override returns (uint256) { return proceeds; }

    function setOperator(address account) external override {
        if (msg.sender != administrator) revert Unauthorized();
        if (account == address(0)) revert ZeroAddress();
        currentOperator = account;
        emit OperatorSet(account);
    }

    function postMargin() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        if (msg.value > 1 ether - margins[msg.sender]) revert LimitExceeded();
        margins[msg.sender] += msg.value;
        emit MarginPosted(msg.sender, msg.value);
    }

    function setDebt(address account, uint256 amount) external override {
        if (msg.sender != currentOperator) revert Unauthorized();
        if (account == address(0)) revert ZeroAddress();
        if (amount > 1 ether) revert LimitExceeded();
        debts[account] = amount;
        emit DebtSet(account, amount);
    }

    function settle(address account) external payable override {
        uint256 collateral = margins[account];
        uint256 debt = debts[account];
        if (debt <= collateral) revert NotLiquidatable();
        if (msg.value == 0) revert ZeroAmount();
        if (msg.value > debt) revert ExcessPayment();
        uint256 payout = (msg.value / debt) * collateral;
        margins[account] = collateral - payout;
        debts[account] = debt - msg.value;
        proceeds += msg.value;
        if (payout != 0) {
            (bool ok, ) = payable(msg.sender).call{value: payout}("");
            if (!ok) revert TransferFailed();
        }
        emit Settled(account, msg.sender, msg.value, payout);
    }

    function collect(address payable recipient, uint256 amount) external override {
        if (msg.sender != administrator) revert Unauthorized();
        if (recipient == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (amount > proceeds) revert InsufficientFunds();
        proceeds -= amount;
        (bool ok, ) = recipient.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Collected(recipient, amount);
    }
}
