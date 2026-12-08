// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IConversionToken, IConversionFeed} from "./IContract.sol";

contract SedgeVersionedConverter is IContract {
    address private immutable administrator;
    address private immutable inputAsset;
    address private immutable outputAsset;
    address private immutable priceFeed;
    uint256 private selectedVersion;
    uint256 private count;

    constructor(address input_, address output_, address feed_) {
        if (input_ == address(0) || output_ == address(0) || feed_ == address(0) || input_ == output_) revert InvalidConfiguration();
        administrator = msg.sender;
        inputAsset = input_;
        outputAsset = output_;
        priceFeed = feed_;
        selectedVersion = 1;
    }

    function admin() external view override returns (address) { return administrator; }
    function inputToken() external view override returns (address) { return inputAsset; }
    function outputToken() external view override returns (address) { return outputAsset; }
    function feed() external view override returns (address) { return priceFeed; }
    function version() external view override returns (uint256) { return selectedVersion; }
    function conversionCount() external view override returns (uint256) { return count; }

    function setVersion(uint256 next) external override {
        if (msg.sender != administrator) revert NotAdmin();
        if (next != 1 && next != 2) revert InvalidVersion();
        selectedVersion = next;
        emit VersionSelected(next);
    }

    function convert(uint256 amount) external override returns (uint256 outputAmount) {
        if (amount == 0) revert ZeroAmount();
        uint256 rate = IConversionFeed(priceFeed).price();
        if (rate == 0) revert InvalidPrice();
        uint256 active = selectedVersion;
        uint256 gross = amount * rate / 1e18;
        outputAmount = active == 1 ? gross : gross - gross / 100;
        if (outputAmount == 0) revert ZeroOutput();
        if (!IConversionToken(inputAsset).transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        if (!IConversionToken(outputAsset).transfer(msg.sender, outputAmount)) revert TransferFailed();
        count += 1;
        emit Converted(msg.sender, active, amount, outputAmount, count);
    }
}
