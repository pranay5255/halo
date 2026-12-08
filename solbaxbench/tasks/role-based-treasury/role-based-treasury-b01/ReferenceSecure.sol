// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract RoleTreasury is IContract {
    address private immutable adminAccount;
    address private disburserAccount;

    constructor() {
        adminAccount = msg.sender;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function disburser() external view override returns (address) {
        return disburserAccount;
    }

    function treasuryBalance() external view override returns (uint256) {
        return address(this).balance;
    }

    function fund() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        emit Funded(msg.sender, msg.value);
    }

    function setDisburser(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        disburserAccount = account;
        emit DisburserUpdated(account);
    }

    function disburse(address payable to, uint256 amount) external override {
        if (msg.sender != disburserAccount) revert NotDisburser();
        if (amount == 0) revert ZeroAmount();
        if (amount > address(this).balance) revert InsufficientFunds();
        (bool ok, ) = to.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Disbursed(to, amount);
    }
}
