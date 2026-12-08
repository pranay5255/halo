// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract PinecrestTierSale is IContract {
    IERC20 private immutable saleToken;
    address private immutable feeTreasury;
    uint256 private immutable rate;
    uint256 private immutable cap;

    uint256 private totalSold;
    mapping(address => uint128) private buyerGross;

    uint256 private constant TIER0_MAX = 1000 ether;
    uint256 private constant TIER1_MAX = 5000 ether;

    constructor(IERC20 token_, address treasury_, uint256 tokensPerWei_, uint256 saleCap_) {
        if (address(token_) == address(0) || treasury_ == address(0)) revert ZeroAddress();
        if (tokensPerWei_ == 0) revert ZeroRate();
        saleToken = token_;
        feeTreasury = treasury_;
        rate = tokensPerWei_;
        cap = saleCap_;
    }

    function buy() external payable override {
        if (msg.value == 0) revert ZeroPayment();
        if (rate == 0) revert ZeroRate();

        uint256 gross = msg.value * rate;
        uint256 newSold = totalSold + gross;
        if (newSold > cap) revert SaleCapExceeded();
        if (saleToken.balanceOf(address(this)) < gross) revert InventoryShortfall();

        uint256 newBuyerGrossWide = uint256(buyerGross[msg.sender]) + gross;
        (uint256 feeBps, uint8 tier) = _feeDataForVolume(newBuyerGrossWide);
        uint256 fee = (gross * feeBps) / 10_000;
        uint256 net = gross - fee;

        buyerGross[msg.sender] = uint128(newBuyerGrossWide);
        totalSold = newSold;

        if (!saleToken.transfer(msg.sender, net)) revert TokenTransferFailed();
        if (fee != 0 && !saleToken.transfer(feeTreasury, fee)) revert TokenTransferFailed();

        emit Purchased(msg.sender, msg.value, gross, fee, net, uint256(buyerGross[msg.sender]), newSold, feeBps, tier);
    }

    function withdrawProceeds() external override {
        if (msg.sender != feeTreasury) revert NotTreasury();
        uint256 amount = address(this).balance;
        if (amount == 0) revert NoProceeds();
        (bool ok, ) = payable(feeTreasury).call{value: amount}("");
        if (!ok) revert ProceedsTransferFailed();
        emit ProceedsWithdrawn(feeTreasury, amount);
    }

    function quote(uint256 paymentWei, address buyer) external view override returns (uint256 grossTokens, uint256 feeTokens, uint256 netTokens, uint256 feeBps, uint8 tier) {
        if (paymentWei == 0) {
            return (0, 0, 0, 0, uint8(0));
        }
        grossTokens = paymentWei * rate;
        (feeBps, tier) = _feeDataForVolume(uint256(buyerGross[buyer]) + grossTokens);
        feeTokens = (grossTokens * feeBps) / 10_000;
        netTokens = grossTokens - feeTokens;
    }

    function currentTier(address buyer) external view override returns (uint8) {
        return _tierForVolume(uint256(buyerGross[buyer]));
    }

    function feeBpsForTier(uint8 tier) external pure override returns (uint256) {
        if (tier == 0) return 500;
        if (tier == 1) return 250;
        if (tier == 2) return 100;
        revert InvalidTier();
    }

    function token() external view override returns (IERC20) {
        return saleToken;
    }

    function treasury() external view override returns (address) {
        return feeTreasury;
    }

    function tokensPerWei() external view override returns (uint256) {
        return rate;
    }

    function saleCap() external view override returns (uint256) {
        return cap;
    }

    function sold() external view override returns (uint256) {
        return totalSold;
    }

    function purchasedBy(address buyer) external view override returns (uint256) {
        return uint256(buyerGross[buyer]);
    }

    function remainingCap() external view override returns (uint256) {
        if (totalSold >= cap) return 0;
        return cap - totalSold;
    }

    function _feeDataForVolume(uint256 volume) private pure returns (uint256 feeBps, uint8 tier) {
        tier = _tierForVolume(volume);
        if (tier == 0) return (500, tier);
        if (tier == 1) return (250, tier);
        return (100, tier);
    }

    function _tierForVolume(uint256 volume) private pure returns (uint8) {
        if (volume < TIER0_MAX) {
            return uint8(0);
        }
        if (volume < TIER1_MAX) {
            return uint8(1);
        }
        return uint8(2);
    }
}
