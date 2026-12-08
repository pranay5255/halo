// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract OsierCounterFirst {
    uint256 private storedCount;

    function applyStep(uint256 amount) external {
        storedCount += amount;
    }
}

contract OsierCounterSecond {
    uint256 private storedCount;

    function applyStep(uint256 amount) external {
        storedCount += amount * 2;
    }
}

contract OsierVersionedCounter is IContract {
    uint256 private storedCount;
    uint256 private storedVersion;
    address private operatorAccount;
    address private immutable adminAccount;
    address private immutable firstImplementation;
    address private immutable secondImplementation;

    constructor() {
        adminAccount = msg.sender;
        storedVersion = 1;
        firstImplementation = address(new OsierCounterFirst());
        secondImplementation = address(new OsierCounterSecond());
    }

    function admin() external view override returns (address) { return adminAccount; }
    function operator() external view override returns (address) { return operatorAccount; }
    function version() external view override returns (uint256) { return storedVersion; }
    function count() external view override returns (uint256) { return storedCount; }

    function setOperator(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        operatorAccount = account;
        emit OperatorSet(account);
    }

    function upgrade() external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (storedVersion != 1) revert FinalVersion();
        storedVersion = 2;
        emit Upgraded(2);
    }

    function advance(uint256 amount) external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        if (amount == 0) revert ZeroAmount();
        address implementation = storedVersion == 1 ? firstImplementation : secondImplementation;
        (bool ok,) = implementation.delegatecall(abi.encodeWithSelector(OsierCounterFirst.applyStep.selector, amount));
        if (!ok) revert CalculationFailed();
        emit Advanced(msg.sender, amount, storedCount);
    }
}
