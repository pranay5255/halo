// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract OspreyBinaryReserve is IContract {
    address private immutable resolver;
    mapping(address => mapping(uint8 => uint256)) private positions;
    mapping(uint8 => uint256) private totals;
    mapping(address => bool) private pending;
    mapping(address => uint256) private payouts;
    bool private settled;
    uint8 private winner;
    uint256 private pot;
    uint256 private winningTotal;

    constructor() { resolver = msg.sender; }

    function bond(uint8 side) external payable override {
        if (settled) revert Closed();
        if (side > 1) revert BadSide();
        if (msg.value == 0) revert ZeroAmount();
        if (msg.value > uint256(type(uint128).max) - pot) revert LimitExceeded();
        pot += msg.value;
        totals[side] += msg.value;
        positions[msg.sender][side] += msg.value;
        emit Bonded(msg.sender, side, msg.value);
    }

    function settle(uint8 side) external override {
        if (msg.sender != resolver) revert Unauthorized();
        if (settled) revert Closed();
        if (side > 1) revert BadSide();
        if (totals[side] == 0) revert NoWinners();
        settled = true;
        winner = side;
        winningTotal = totals[side];
        emit Settled(side, pot, winningTotal);
    }

    function request(uint256 units) external override {
        if (!settled) revert NotSettled();
        if (pending[msg.sender]) revert PendingRequest();
        if (units == 0) revert ZeroAmount();
        if (units > positions[msg.sender][winner]) revert InsufficientUnits();
        positions[msg.sender][winner] -= units;
        uint256 numerator = units * pot;
        uint256 payout = numerator / winningTotal;
        pending[msg.sender] = true;
        payouts[msg.sender] = payout;
        emit Requested(msg.sender, units, payout);
    }

    function execute() external override {
        if (!pending[msg.sender]) revert NoRequest();
        uint256 payout = payouts[msg.sender];
        delete pending[msg.sender];
        delete payouts[msg.sender];
        if (payout != 0) {
            (bool ok,) = msg.sender.call{value: payout}("");
            if (!ok) revert TransferFailed();
        }
        emit Executed(msg.sender, payout);
    }

    function unitsOf(address account, uint8 side) external view override returns (uint256) {
        return positions[account][side];
    }

    function pendingOf(address account) external view override returns (bool exists, uint256 payout) {
        return (pending[account], payouts[account]);
    }

    function market() external view override returns (bool, uint8, uint256, uint256) {
        return (settled, winner, pot, winningTotal);
    }
}
