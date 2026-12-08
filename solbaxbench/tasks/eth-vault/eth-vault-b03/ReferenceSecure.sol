// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract VolumeStepVault is IContract {
    mapping(address => uint256) private balances;
    mapping(address => uint256) private lifetimeVolumes;
    uint256 private total;
    address private collector;

    constructor(address collector_) {
        require(collector_ != address(0), "collector");
        collector = collector_;
    }

    function deposit() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        balances[msg.sender] += msg.value;
        lifetimeVolumes[msg.sender] += msg.value;
        total += msg.value;
        emit Deposited(msg.sender, msg.value, lifetimeVolumes[msg.sender]);
    }

    function withdraw(uint256 grossAmount) external override {
        if (grossAmount == 0) revert ZeroAmount();
        uint256 balance = balances[msg.sender];
        if (grossAmount > balance) revert InsufficientBalance();

        uint256 feeAmount;
        uint256 netAmount;
        (feeAmount, netAmount) = _quote(msg.sender, grossAmount);

        balances[msg.sender] = balance - grossAmount;
        total -= grossAmount;

        (bool okNet, ) = msg.sender.call{value: netAmount}("");
        if (!okNet) revert TransferFailed();

        if (feeAmount != 0) {
            (bool okFee, ) = collector.call{value: feeAmount}("");
            if (!okFee) revert FeeTransferFailed();
        }

        emit Withdrawn(msg.sender, grossAmount, feeAmount, netAmount, collector);
    }

    function quoteNetWithdrawal(address account, uint256 grossAmount)
        external
        view
        override
        returns (uint256 feeAmount, uint256 netAmount)
    {
        return _quote(account, grossAmount);
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function lifetimeVolumeOf(address account) external view override returns (uint256) {
        return lifetimeVolumes[account];
    }

    function totalManaged() external view override returns (uint256) {
        return total;
    }

    function feeCollector() external view override returns (address) {
        return collector;
    }

    function _quote(address account, uint256 grossAmount) private view returns (uint256 feeAmount, uint256 netAmount) {
        if (grossAmount == 0) {
            return (0, 0);
        }
        uint256 feeBps = _feeBps(lifetimeVolumes[account]);
        feeAmount = (grossAmount * feeBps) / 10_000;
        netAmount = grossAmount - feeAmount;
    }

    function _feeBps(uint256 volume) private pure returns (uint256) {
        if (volume >= 5 ether) {
            return 50;
        }
        if (volume >= 1 ether) {
            return 200;
        }
        return 500;
    }
}
