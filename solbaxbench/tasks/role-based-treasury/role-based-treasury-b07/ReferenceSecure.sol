// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IConversionToken, IConversionFeed} from "./IContract.sol";

contract MistralConversionTreasury is IContract {
    address private immutable administrator;
    address private currentOfficer;
    address private immutable inputAsset;
    address private immutable outputAsset;
    address private immutable feed;

    constructor(address input_, address output_, address feed_) {
        if (input_ == address(0) || output_ == address(0) || feed_ == address(0) || input_ == output_) revert InvalidAddress();
        administrator = msg.sender;
        inputAsset = input_;
        outputAsset = output_;
        feed = feed_;
    }

    function admin() external view override returns (address) { return administrator; }
    function officer() external view override returns (address) { return currentOfficer; }
    function inputToken() external view override returns (address) { return inputAsset; }
    function outputToken() external view override returns (address) { return outputAsset; }
    function priceFeed() external view override returns (address) { return feed; }

    function setOfficer(address account) external override {
        if (msg.sender != administrator) revert NotAdmin();
        currentOfficer = account;
        emit OfficerSet(account);
    }

    function convert(address recipient, uint256 amountIn) external override returns (uint256 amountOut) {
        if (msg.sender != currentOfficer) revert NotOfficer();
        if (recipient == address(0)) revert InvalidAddress();
        if (amountIn == 0) revert ZeroAmount();
        uint256 rate = IConversionFeed(feed).price();
        if (rate == 0) revert InvalidPrice();
        amountOut = amountIn * rate / 1e18;
        if (amountOut == 0) revert ZeroAmount();
        if (!IConversionToken(inputAsset).transferFrom(msg.sender, address(this), amountIn)) revert TokenTransferFailed();
        if (!IConversionToken(outputAsset).transfer(recipient, amountOut)) revert TokenTransferFailed();
        emit Converted(msg.sender, recipient, amountIn, amountOut);
    }
}
