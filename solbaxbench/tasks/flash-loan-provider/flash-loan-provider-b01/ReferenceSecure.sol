// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, ILoanCallback} from "./IContract.sol";

contract CoralRequestLoanPool is IContract {
    mapping(address => uint256) private requests;

    function fund() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        emit Funded(msg.sender, msg.value);
    }

    function request(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (requests[msg.sender] != 0) revert PendingRequest();
        requests[msg.sender] = amount;
        emit Requested(msg.sender, amount);
    }

    function pending(address account) external view override returns (uint256) {
        return requests[account];
    }

    function execute() external override {
        uint256 amount = requests[msg.sender];
        if (amount == 0) revert NoRequest();
        uint256 beforeBalance = address(this).balance;
        if (beforeBalance < amount) revert InsufficientLiquidity();
        uint256 fee = amount / 100 + (amount % 100 == 0 ? 0 : 1);
        delete requests[msg.sender];
        (bool ok, ) = msg.sender.call{value: amount}(
            abi.encodeCall(ILoanCallback.onLoan, (amount, fee))
        );
        if (!ok) revert CallbackFailed();
        uint256 afterBalance = address(this).balance;
        if (afterBalance < beforeBalance || afterBalance - beforeBalance < fee) revert Shortfall();
        emit Executed(msg.sender, amount, fee);
    }

    function repay() external payable override {
        emit Repaid(msg.sender, msg.value);
    }
}
