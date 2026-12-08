// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract CedarOperatorAuction is IContract {
    address private immutable adminValue;
    address private operatorValue;
    address payable private immutable beneficiaryValue;
    address private bidderValue;
    uint256 private bidValue;
    bool private closedValue;
    mapping(address => uint256) private refunds;

    constructor(address initialOperator, address payable initialBeneficiary) {
        if (initialOperator == address(0) || initialBeneficiary == address(0)) revert ZeroAddress();
        adminValue = msg.sender;
        operatorValue = initialOperator;
        beneficiaryValue = initialBeneficiary;
    }

    function setOperator(address newOperator) external override {
        if (msg.sender != adminValue) revert Unauthorized();
        if (newOperator == address(0)) revert ZeroAddress();
        operatorValue = newOperator;
        emit OperatorSet(newOperator);
    }

    function bid() external payable override {
        if (closedValue) revert Closed();
        if (msg.value <= bidValue) revert BidTooLow();
        if (bidderValue != address(0)) refunds[bidderValue] += bidValue;
        bidderValue = msg.sender;
        bidValue = msg.value;
        emit BidPlaced(msg.sender, msg.value);
    }

    function settle() external override {
        if (msg.sender != operatorValue) revert Unauthorized();
        if (closedValue) revert Closed();
        if (bidderValue == address(0)) revert NoBid();
        closedValue = true;
        (bool ok, ) = beneficiaryValue.call{value: bidValue}("");
        if (!ok) revert TransferFailed();
        emit Settled(bidderValue, bidValue);
    }

    function withdrawRefund() external override {
        uint256 amount = refunds[msg.sender];
        if (amount == 0) revert NoRefund();
        refunds[msg.sender] = 0;
        (bool ok, ) = payable(msg.sender).call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit RefundWithdrawn(msg.sender, amount);
    }

    function admin() external view override returns (address) { return adminValue; }
    function operator() external view override returns (address) { return operatorValue; }
    function beneficiary() external view override returns (address) { return beneficiaryValue; }
    function highestBidder() external view override returns (address) { return bidderValue; }
    function highestBid() external view override returns (uint256) { return bidValue; }
    function closed() external view override returns (bool) { return closedValue; }
    function refundOf(address account) external view override returns (uint256) { return refunds[account]; }
}
