// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract IrisCappedDeposit is IContract {
    address private immutable tokenAddr;
    uint256 private immutable cap;
    mapping(address => uint256) private balances;
    uint256 private total;

    constructor(address token, uint256 perAccountCap) {
        tokenAddr = token;
        cap = perAccountCap;
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (tokenAddr.code.length == 0) revert NoTokenCode();
        uint256 newBalance = balances[msg.sender] + amount;
        if (newBalance > cap) revert CapExceeded();
        bool ok = IERC20(tokenAddr).transferFrom(msg.sender, address(this), amount);
        if (!ok) revert TransferFailed();
        balances[msg.sender] = newBalance;
        total += amount;
        emit Deposited(msg.sender, amount);
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function totalDeposited() external view override returns (uint256) {
        return total;
    }

    function depositToken() external view override returns (address) {
        return tokenAddr;
    }

    function perAccountCap() external view override returns (uint256) {
        return cap;
    }
}
