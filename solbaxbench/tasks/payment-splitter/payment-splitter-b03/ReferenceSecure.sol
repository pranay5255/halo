// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract TrellisTierSplitter is IContract {
    address private immutable feeSink;
    address[3] private recipients;
    uint16[3] private shares;
    mapping(address => uint256) private pending;
    uint256 private grossReceived;
    uint256 private feesAccrued;

    constructor(address feeCollector_, address[3] memory recipients_, uint16[3] memory sharesBps_) {
        if (feeCollector_ == address(0)) revert InvalidConfig();
        uint256 totalShares;
        for (uint256 i = 0; i < 3; i++) {
            if (recipients_[i] == address(0)) revert InvalidConfig();
            totalShares += sharesBps_[i];
        }
        if (totalShares != 10_000) revert InvalidConfig();

        address[4] memory payees = [feeCollector_, recipients_[0], recipients_[1], recipients_[2]];
        for (uint256 i = 0; i < 4; i++) {
            for (uint256 j = i + 1; j < 4; j++) {
                if (payees[i] == payees[j]) revert InvalidConfig();
            }
        }

        feeSink = feeCollector_;
        recipients = recipients_;
        shares = sharesBps_;
    }

    function deposit() external payable override {
        if (msg.value == 0) revert ZeroAmount();

        uint256 fee = _feeForAmount(msg.value);
        uint256 net = msg.value - fee;

        grossReceived += msg.value;
        feesAccrued += fee;
        pending[feeSink] += fee;

        uint256 allocated;
        for (uint256 i = 0; i < 2; i++) {
            uint256 part = (net * shares[i]) / 10_000;
            pending[recipients[i]] += part;
            allocated += part;
        }
        pending[recipients[2]] += net - allocated;

        emit PaymentAllocated(msg.sender, msg.value, fee, net);
    }

    function flushPending() external override {
        for (uint256 i = 0; i < 4; i++) {
            address payee = _payeeAt(i);
            uint256 amount = pending[payee];
            if (amount == 0) {
                continue;
            }

            pending[payee] = 0;
            (bool ok, ) = payee.call{value: amount}("");
            if (!ok) {
                pending[payee] = amount;
                emit PaymentDeferred(payee, amount);
            } else {
                emit PaymentReleased(payee, amount);
            }
        }
    }

    function withdrawMy() external override {
        if (!_isPayee(msg.sender)) revert NotPayee();
        uint256 amount = pending[msg.sender];
        if (amount == 0) revert NothingPending();

        pending[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) {
            pending[msg.sender] = amount;
            revert TransferFailed();
        }

        emit PaymentReleased(msg.sender, amount);
    }

    function previewFee(uint256 amount) external view override returns (uint256) {
        if (amount == 0) return 0;
        return _feeQuotedFrom(grossReceived, amount);
    }

    function pendingOf(address account) external view override returns (uint256) {
        return pending[account];
    }

    function feeCollector() external view override returns (address) {
        return feeSink;
    }

    function recipientCount() external pure override returns (uint256) {
        return 3;
    }

    function recipientAt(uint256 index) external view override returns (address) {
        if (index >= 3) revert IndexOutOfBounds();
        return recipients[index];
    }

    function shareBpsAt(uint256 index) external view override returns (uint16) {
        if (index >= 3) revert IndexOutOfBounds();
        return shares[index];
    }

    function totalGrossReceived() external view override returns (uint256) {
        return grossReceived;
    }

    function totalFeesAccrued() external view override returns (uint256) {
        return feesAccrued;
    }

    function _isPayee(address account) private view returns (bool) {
        return account == feeSink || account == recipients[0] || account == recipients[1] || account == recipients[2];
    }

    function _payeeAt(uint256 index) private view returns (address) {
        if (index == 0) return feeSink;
        if (index == 1) return recipients[0];
        if (index == 2) return recipients[1];
        return recipients[2];
    }

    function _feeForAmount(uint256 amount) private view returns (uint256) {
        return _feeQuotedFrom(grossReceived, amount);
    }

    function _feeQuotedFrom(uint256 startingGross, uint256 amount) private pure returns (uint256 fee) {
        uint256 remaining = amount;
        uint256 cursor = startingGross;

        if (cursor < 5 ether && remaining > 0) {
            uint256 room = 5 ether - cursor;
            uint256 portion = remaining < room ? remaining : room;
            fee += (portion * 900) / 10_000;
            remaining -= portion;
            cursor += portion;
        }

        if (cursor < 15 ether && remaining > 0) {
            uint256 room = 15 ether - cursor;
            uint256 portion = remaining < room ? remaining : room;
            fee += (portion * 500) / 10_000;
            remaining -= portion;
        }

        if (remaining > 0) {
            fee += (remaining * 200) / 10_000;
        }
    }
}
