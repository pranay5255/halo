// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract SpruceTierTreasury is IContract {
    address private immutable adminAccount;
    IERC20 private immutable payoutToken;
    address private cashierAccount;
    address private collectorAccount;
    uint256 private firstTierVolume;
    uint256 private secondTierVolume;
    uint256 private firstTierFeeBpsValue;
    uint256 private secondTierFeeBpsValue;
    uint256 private thirdTierFeeBpsValue;
    mapping(address => uint256) private volumes;

    constructor(
        address tokenAddress,
        address initialFeeCollector,
        uint256 initialTierOneVolume,
        uint256 initialTierTwoVolume,
        uint256 initialBaseFeeBps,
        uint256 initialTierOneFeeBps,
        uint256 initialTierTwoFeeBps
    ) {
        if (tokenAddress == address(0) || initialFeeCollector == address(0)) revert ZeroAddress();
        _validateFeeConfig(
            initialTierOneVolume,
            initialTierTwoVolume,
            initialBaseFeeBps,
            initialTierOneFeeBps,
            initialTierTwoFeeBps
        );
        adminAccount = msg.sender;
        payoutToken = IERC20(tokenAddress);
        collectorAccount = initialFeeCollector;
        firstTierVolume = initialTierOneVolume;
        secondTierVolume = initialTierTwoVolume;
        firstTierFeeBpsValue = initialBaseFeeBps;
        secondTierFeeBpsValue = initialTierOneFeeBps;
        thirdTierFeeBpsValue = initialTierTwoFeeBps;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function token() external view override returns (address) {
        return address(payoutToken);
    }

    function cashier() external view override returns (address) {
        return cashierAccount;
    }

    function feeCollector() external view override returns (address) {
        return collectorAccount;
    }

    function treasuryBalance() external view override returns (uint256) {
        return payoutToken.balanceOf(address(this));
    }

    function volumeOf(address account) external view override returns (uint256) {
        return volumes[account];
    }

    function tierOneVolume() external view override returns (uint256) {
        return firstTierVolume;
    }

    function tierTwoVolume() external view override returns (uint256) {
        return secondTierVolume;
    }

    function baseFeeBps() external view override returns (uint256) {
        return firstTierFeeBpsValue;
    }

    function tierOneFeeBps() external view override returns (uint256) {
        return secondTierFeeBpsValue;
    }

    function tierTwoFeeBps() external view override returns (uint256) {
        return thirdTierFeeBpsValue;
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        bool ok = payoutToken.transferFrom(msg.sender, address(this), amount);
        if (!ok) revert TransferFailed();
        emit Deposited(msg.sender, amount);
    }

    function setCashier(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        cashierAccount = account;
        emit CashierUpdated(account);
    }

    function setFeeCollector(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (account == address(0)) revert ZeroAddress();
        collectorAccount = account;
        emit FeeCollectorUpdated(account);
    }

    function configureFeeSchedule(
        uint256 newTierOneVolume,
        uint256 newTierTwoVolume,
        uint256 newBaseFeeBps,
        uint256 newTierOneFeeBps,
        uint256 newTierTwoFeeBps
    ) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        _validateFeeConfig(
            newTierOneVolume,
            newTierTwoVolume,
            newBaseFeeBps,
            newTierOneFeeBps,
            newTierTwoFeeBps
        );
        firstTierVolume = newTierOneVolume;
        secondTierVolume = newTierTwoVolume;
        firstTierFeeBpsValue = newBaseFeeBps;
        secondTierFeeBpsValue = newTierOneFeeBps;
        thirdTierFeeBpsValue = newTierTwoFeeBps;
        emit FeeScheduleUpdated(newTierOneVolume, newTierTwoVolume, newBaseFeeBps, newTierOneFeeBps, newTierTwoFeeBps);
    }

    function quoteDisbursement(address cashierAccountInput, uint256 grossAmount)
        external
        view
        override
        returns (uint256 feeAmount, uint256 netAmount, uint256 feeBps)
    {
        feeBps = _feeBpsForVolume(volumes[cashierAccountInput]);
        if (grossAmount == 0) {
            return (0, 0, feeBps);
        }
        feeAmount = (grossAmount * feeBps) / 10000;
        netAmount = grossAmount - feeAmount;
    }

    function disburse(address recipient, uint256 grossAmount) external override {
        if (msg.sender != cashierAccount) revert NotCashier();
        if (grossAmount == 0) revert ZeroAmount();

        uint256 feeBps = _feeBpsForVolume(volumes[msg.sender]);
        uint256 feeAmount = (grossAmount * feeBps) / 10000;
        uint256 netAmount = grossAmount - feeAmount;

        if (feeAmount != 0) {
            bool feeOk = payoutToken.transfer(collectorAccount, feeAmount);
            if (!feeOk) revert TransferFailed();
        }

        bool payoutOk = payoutToken.transfer(recipient, netAmount);
        if (!payoutOk) revert TransferFailed();

        volumes[msg.sender] += grossAmount;
        emit Disbursed(recipient, grossAmount, feeAmount, feeBps);
    }

    function _validateFeeConfig(
        uint256 newTierOneVolume,
        uint256 newTierTwoVolume,
        uint256 newBaseFeeBps,
        uint256 newTierOneFeeBps,
        uint256 newTierTwoFeeBps
    ) private pure {
        if (newTierTwoVolume < newTierOneVolume) revert InvalidFeeConfig();
        if (newBaseFeeBps > 10000 || newTierOneFeeBps > 10000 || newTierTwoFeeBps > 10000) {
            revert InvalidFeeConfig();
        }
    }

    function _feeBpsForVolume(uint256 currentVolume) private view returns (uint256) {
        if (currentVolume >= secondTierVolume) {
            return thirdTierFeeBpsValue;
        }
        if (currentVolume >= firstTierVolume) {
            return secondTierFeeBpsValue;
        }
        return firstTierFeeBpsValue;
    }
}
