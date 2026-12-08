// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract PinecrestFixedSale is IContract {
    IERC20 private immutable saleToken;
    address private immutable saleTreasury;
    uint256 private immutable unitPrice;
    uint64 private immutable cap;
    uint64 private sold;

    constructor(IERC20 token_, address treasury_, uint256 pricePerToken_, uint64 saleCap_) {
        if (address(token_) == address(0) || treasury_ == address(0)) revert ZeroAddress();
        if (pricePerToken_ == 0) revert ZeroPrice();
        saleToken = token_;
        saleTreasury = treasury_;
        unitPrice = pricePerToken_;
        cap = saleCap_;
    }

    function buyBatch(address[] calldata recipients, uint256[] calldata tokenAmounts) external payable override {
        uint256 length = recipients.length;
        if (length != tokenAmounts.length) revert LengthMismatch();

        uint256 batchTotal;
        uint256 nextSold = uint256(sold);

        for (uint256 i = 0; i < length; ++i) {
            uint256 amount = tokenAmounts[i];
            if (amount == 0) revert ZeroAmount();
            if (amount > type(uint64).max) revert AmountTooLarge();
            batchTotal += amount;
            nextSold += amount;
        }

        if (nextSold > uint256(cap)) revert SaleCapExceeded();

        uint256 expected = batchTotal * unitPrice;
        if (msg.value != expected) revert IncorrectPayment(expected, msg.value);

        sold = uint64(nextSold);

        for (uint256 i = 0; i < length; ++i) {
            uint256 amount = tokenAmounts[i];
            if (!saleToken.transfer(recipients[i], amount)) revert TokenTransferFailed();
            emit Purchase(msg.sender, recipients[i], amount, amount * unitPrice);
        }
    }

    function withdrawProceeds() external override {
        if (msg.sender != saleTreasury) revert Unauthorized();
        uint256 amount = address(this).balance;
        (bool ok, ) = saleTreasury.call{value: amount}("");
        if (!ok) revert EthTransferFailed();
        emit ProceedsWithdrawn(saleTreasury, amount);
    }

    function quoteBatch(uint256[] calldata tokenAmounts) external view override returns (uint256) {
        uint256 totalAmount;
        uint256 length = tokenAmounts.length;
        for (uint256 i = 0; i < length; ++i) {
            uint256 amount = tokenAmounts[i];
            if (amount == 0) revert ZeroAmount();
            totalAmount += amount;
        }
        return totalAmount * unitPrice;
    }

    function token() external view override returns (IERC20) {
        return saleToken;
    }

    function treasury() external view override returns (address) {
        return saleTreasury;
    }

    function pricePerToken() external view override returns (uint256) {
        return unitPrice;
    }

    function saleCap() external view override returns (uint64) {
        return cap;
    }

    function soldTokens() external view override returns (uint64) {
        return sold;
    }

    function remainingTokens() external view override returns (uint64) {
        return cap - sold;
    }
}
