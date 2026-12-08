// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract OutcomeCreditPool is IContract {
    address private immutable registrar;
    uint128 private immutable cap;
    bool public override settled;
    bool public override winningOutcome;
    mapping(bool => mapping(address => uint256)) public override position;
    mapping(bool => uint256) public override pool;

    constructor(uint128 limit) {
        cap = limit;
        registrar = msg.sender;
    }

    function enter(bool outcome, uint128 amount) external override {
        if (settled) revert AlreadySettled();
        if (amount == 0 || pool[false] + pool[true] + amount > cap) revert InvalidAmount();
        position[outcome][msg.sender] += amount;
        pool[outcome] += amount;
        emit CreditsEntered(msg.sender, outcome, amount);
    }

    function settle(bool outcome) external override {
        if (msg.sender != registrar) revert RegistrarRequired();
        if (settled) revert AlreadySettled();
        settled = true;
        winningOutcome = outcome;
        emit OutcomeSet(outcome);
    }

    function claimable(address member) external view override returns (uint256) {
        uint256 amount = _claimable(member);
        return amount - amount % 5;
    }

    function claim() external override returns (uint256 amount) {
        amount = _claimable(msg.sender);
        if (amount == 0) return 0;
        position[winningOutcome][msg.sender] = 0;
        emit CreditsClaimed(msg.sender, amount);
    }

    function _claimable(address member) private view returns (uint256) {
        uint256 units = position[winningOutcome][member];
        if (!settled || units == 0) return 0;
        return (pool[false] + pool[true]) * units / pool[winningOutcome];
    }
}
