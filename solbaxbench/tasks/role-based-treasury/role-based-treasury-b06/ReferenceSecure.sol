// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract CypressPayrollTreasury is IContract {
    address private immutable payoutToken;
    address private treasuryAdmin;
    address private payoutDispatcher;
    uint256 private cumulativeSpent;

    constructor(address token_, address admin_, address dispatcher_) {
        if (token_ == address(0) || admin_ == address(0) || dispatcher_ == address(0)) revert ZeroAddress();
        payoutToken = token_;
        treasuryAdmin = admin_;
        payoutDispatcher = dispatcher_;
    }

    function setDispatcher(address newDispatcher) external override {
        if (msg.sender != treasuryAdmin) revert NotAdmin();
        if (newDispatcher == address(0)) revert ZeroAddress();
        address previous = payoutDispatcher;
        payoutDispatcher = newDispatcher;
        emit DispatcherUpdated(previous, newDispatcher);
    }

    function batchDisburse(address[] calldata recipients, uint256[] calldata amounts, bytes32 batchId)
        external
        override
        returns (uint256 totalAmount)
    {
        if (msg.sender != payoutDispatcher) revert NotDispatcher();
        uint256 length = recipients.length;
        if (length == 0) revert EmptyBatch();
        if (length != amounts.length) revert LengthMismatch();

        IERC20 erc20 = IERC20(payoutToken);
        for (uint256 i = 0; i < length; i++) {
            address recipient = recipients[i];
            uint256 amount = amounts[i];
            if (recipient == address(0)) revert ZeroAddress();
            if (amount == 0) revert ZeroAmount();
            bool ok = erc20.transfer(recipient, amount);
            if (!ok) revert TokenTransferFailed();
            totalAmount += amount;
            emit Disbursement(batchId, recipient, amount);
        }

        cumulativeSpent += totalAmount;
        emit BatchDisbursed(msg.sender, batchId, length, totalAmount);
    }

    function token() external view override returns (address) {
        return payoutToken;
    }

    function admin() external view override returns (address) {
        return treasuryAdmin;
    }

    function dispatcher() external view override returns (address) {
        return payoutDispatcher;
    }

    function spentTotal() external view override returns (uint256) {
        return cumulativeSpent;
    }
}
