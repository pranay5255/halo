// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract MarigoldRoyaltyRequestMarket is IContract {
    IContract.ListingView private sale;
    address[2] private royaltyCreators;
    mapping(address => uint256) private accruedRoyalties;

    constructor(
        address seller,
        address firstCreator,
        address secondCreator,
        uint256 tokenId,
        uint256 price,
        uint64 royaltyBps
    ) {
        if (seller == address(0)) revert InvalidSeller();
        if (
            firstCreator == address(0) ||
            secondCreator == address(0) ||
            firstCreator == secondCreator
        ) revert InvalidCreator();
        if (price == 0) revert InvalidPrice();
        if (royaltyBps > 10_000) revert InvalidRoyalty();

        sale.seller = seller;
        sale.tokenId = tokenId;
        sale.price = price;
        sale.royaltyBps = royaltyBps;
        royaltyCreators[0] = firstCreator;
        royaltyCreators[1] = secondCreator;
    }

    function requestPurchase() external payable override {
        if (sale.settled) revert ListingSettled();
        if (sale.requested) revert PurchaseAlreadyRequested();
        if (msg.value != sale.price) {
            revert IncorrectPayment(sale.price, msg.value);
        }

        sale.pendingBuyer = msg.sender;
        sale.requested = true;
        emit PurchaseRequested(msg.sender, sale.tokenId, sale.price);
    }

    function executeSale() external override {
        if (!sale.requested) revert NoPendingPurchase();

        uint256 royaltyTotal =
            (sale.price * uint256(sale.royaltyBps)) / 10_000;
        uint256 sellerProceeds = sale.price - royaltyTotal;
        address buyer = sale.pendingBuyer;

        sale.pendingBuyer = address(0);
        sale.requested = false;
        sale.settled = true;

        for (uint256 i = 0; i < 2; ++i) {
            uint256 share = i == 0
                ? royaltyTotal / 2
                : royaltyTotal - royaltyTotal / 2;
            if (share == 0) continue;

            address creator = royaltyCreators[i];
            (bool delivered, ) = creator.call{value: share}("");
            if (!delivered) {
                accruedRoyalties[creator] += share;
                emit RoyaltyRecorded(creator, share);
            }
        }

        if (sellerProceeds != 0) {
            (bool sellerPaid, ) = sale.seller.call{value: sellerProceeds}("");
            if (!sellerPaid) revert TransferFailed();
        }

        emit SaleSettled(
            buyer,
            sale.seller,
            sale.tokenId,
            sellerProceeds,
            royaltyTotal
        );
    }

    function withdrawRoyalty() external override {
        uint256 amount = accruedRoyalties[msg.sender];
        if (amount == 0) revert NoRoyalty();

        accruedRoyalties[msg.sender] = 0;
        (bool paid, ) = msg.sender.call{value: amount}("");
        if (!paid) revert TransferFailed();
        emit RoyaltyWithdrawn(msg.sender, amount);
    }

    function royaltyOwed(address account)
        external
        view
        override
        returns (uint256)
    {
        return accruedRoyalties[account];
    }

    function listing()
        external
        view
        override
        returns (IContract.ListingView memory)
    {
        return sale;
    }
}
