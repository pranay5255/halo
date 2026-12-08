// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract BrambleFeeBatchToken is IContract {
    uint256 private constant TOTAL_SUPPLY = 10 ** 30 * 10 ** 18;
    uint256 private constant WHOLE = 10 ** 18;
    uint64 private constant TIER1_WHOLE = 10_000;
    uint64 private constant TIER2_WHOLE = 1_000_000;

    address private immutable feeCollectorAddr;
    mapping(address => uint256) private balances;

    constructor(address feeCollector_) {
        if (feeCollector_ == address(0)) revert ZeroAddress();
        feeCollectorAddr = feeCollector_;
        balances[msg.sender] = TOTAL_SUPPLY;
        emit Transfer(address(0), msg.sender, TOTAL_SUPPLY);
    }

    function totalSupply() external view override returns (uint256) {
        return TOTAL_SUPPLY;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function feeCollector() external view override returns (address) {
        return feeCollectorAddr;
    }

    function transfer(address to, uint256 amount) external override returns (bool) {
        if (to == address(0)) revert ZeroAddressRecipient();
        if (amount == 0) revert ZeroAmount();
        uint256 bal = balances[msg.sender];
        if (bal < amount) revert InsufficientBalance();
        balances[msg.sender] = bal - amount;
        balances[to] += amount;
        emit Transfer(msg.sender, to, amount);
        return true;
    }

    function batchTransfer(address[] calldata recipients, uint256[] calldata amounts)
        external
        override
        returns (uint256 totalAmount, uint256 fee)
    {
        uint256 n = recipients.length;
        if (n == 0) revert EmptyBatch();
        if (n != amounts.length) revert LengthMismatch();
        uint256 total;
        for (uint256 i; i < n; ++i) {
            if (recipients[i] == address(0)) revert ZeroAddressRecipient();
            total += amounts[i];
        }
        fee = _feeOf(total);
        uint256 debit = total + fee;
        uint256 bal = balances[msg.sender];
        if (bal < debit) revert InsufficientBalance();
        balances[msg.sender] = bal - debit;
        balances[feeCollectorAddr] += fee;
        for (uint256 i; i < n; ++i) {
            balances[recipients[i]] += amounts[i];
        }
        emit BatchTransfer(msg.sender, n, total, fee);
        return (total, fee);
    }

    function feeQuote(uint256 volume) external view override returns (uint256 fee, uint8 tier) {
        tier = _tierOf(volume);
        fee = volume * _bpsOf(tier) / 10_000;
    }

    function _tierOf(uint256 volume) private pure returns (uint8 tier) {
        uint256 whole = volume / WHOLE;
        if (whole > type(uint64).max) return 2;
        uint64 w = uint64(whole);
        if (w >= TIER2_WHOLE) return 2;
        if (w >= TIER1_WHOLE) return 1;
        return 0;
    }

    function _bpsOf(uint8 tier) private pure returns (uint256) {
        if (tier == 2) return 100;
        if (tier == 1) return 25;
        return 0;
    }

    function _feeOf(uint256 volume) private pure returns (uint256) {
        return volume * _bpsOf(_tierOf(volume)) / 10_000;
    }
}
