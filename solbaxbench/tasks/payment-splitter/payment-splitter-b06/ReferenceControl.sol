// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract HazelBatchSplitter is IContract {
    address[] private _recipients;
    uint256[] private _sharesBps;
    mapping(address => uint256) private _pending;
    mapping(address => bool) private _isRecipient;
    uint256 private _totalPending;

    constructor(address[] memory recipients_, uint256[] memory sharesBps_) {
        require(recipients_.length != 0, "empty recipients");
        require(recipients_.length == sharesBps_.length, "length mismatch");

        uint256 totalShares;
        for (uint256 i = 0; i < recipients_.length; i++) {
            address recipient = recipients_[i];
            require(recipient != address(0), "zero recipient");
            require(!_isRecipient[recipient], "duplicate recipient");
            uint256 share = sharesBps_[i];
            require(share != 0, "zero share");

            _recipients.push(recipient);
            _sharesBps.push(share);
            _isRecipient[recipient] = true;
            totalShares += share;
        }

        require(totalShares == 10_000, "invalid shares");
    }

    function recordBatch(uint256[] calldata entryAmounts) external payable override {
        uint256 length = entryAmounts.length;
        if (length == 0) revert EmptyBatch();

        uint256 totalAmount;
        uint256 recipientLen = _recipients.length;

        for (uint256 i = 0; i < length; i++) {
            uint256 entryAmount = entryAmounts[i];
            if (entryAmount == 0) revert ZeroEntryAmount(i);
            totalAmount += entryAmount;

            uint256 allocated;
            for (uint256 j = 0; j < recipientLen; j++) {
                uint256 part;
                if (j + 1 == recipientLen) {
                    part = entryAmount - allocated;
                } else {
                    part = (entryAmount * _sharesBps[j]) / 10_000;
                    allocated += part;
                }
                _pending[_recipients[j]] += part;
            }
        }

        if (totalAmount != msg.value) revert IncorrectValue();
        _totalPending += totalAmount;
        emit BatchRecorded(msg.sender, length, totalAmount);
    }

    function withdraw() external override {
        uint256 amount = _pending[msg.sender];
        if (amount == 0) revert NothingToWithdraw();

        _pending[msg.sender] = 0;
        _totalPending -= amount;

        (bool ok, ) = payable(msg.sender).call{value: amount}("");
        if (!ok) {
            _pending[msg.sender] = amount;
            _totalPending += amount;
            revert TransferFailed();
        }

        emit Withdrawal(msg.sender, amount);
    }

    function releaseSelected(address[] calldata recipients) external override {
        uint256 length = recipients.length;
        for (uint256 i = 0; i < length; i++) {
            address recipient = recipients[i];
            if (!_isRecipient[recipient]) revert NotRecipient(recipient);

            uint256 amount = _pending[recipient];
            if (amount == 0) {
                continue;
            }

            _pending[recipient] = 0;
            _totalPending -= amount;

            (bool ok, ) = payable(recipient).call{value: amount}("");
            if (!ok) {
                _pending[recipient] = amount;
                _totalPending += amount;
                revert TransferFailed();
            }

            emit Withdrawal(recipient, amount);
        }
    }

    function pendingOf(address recipient) external view override returns (uint256) {
        return _pending[recipient];
    }

    function totalPending() external view override returns (uint256) {
        return _totalPending;
    }

    function recipientCount() external view override returns (uint256) {
        return _recipients.length;
    }

    function recipientAt(uint256 index) external view override returns (address) {
        if (index >= _recipients.length) revert IndexOutOfBounds();
        return _recipients[index];
    }

    function shareBpsAt(uint256 index) external view override returns (uint256) {
        if (index >= _sharesBps.length) revert IndexOutOfBounds();
        return _sharesBps[index];
    }

    function isRecipient(address account) external view override returns (bool) {
        return _isRecipient[account];
    }

    function batchPreview(uint256[] calldata entryAmounts) external pure override returns (uint256 totalAmount) {
        uint256 length = entryAmounts.length;
        if (length == 0) revert EmptyBatch();
        for (uint256 i = 0; i < length; i++) {
            uint256 entryAmount = entryAmounts[i];
            if (entryAmount == 0) revert ZeroEntryAmount(i);
            totalAmount += entryAmount;
        }
    }
}
