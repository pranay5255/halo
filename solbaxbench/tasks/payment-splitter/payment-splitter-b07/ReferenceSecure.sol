// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract GladeConversionSplitter is IContract {
    address private immutable inputToken;
    address private immutable outputToken;
    address private immutable priceFeed;
    address[3] private recipients;

    constructor(address input_, address output_, address feed_, address first_, address second_, address third_) {
        if (input_ == address(0) || output_ == address(0) || feed_ == address(0) || input_ == output_ || first_ == address(0) || second_ == address(0) || third_ == address(0) || first_ == second_ || first_ == third_ || second_ == third_) revert InvalidConfiguration();
        inputToken = input_;
        outputToken = output_;
        priceFeed = feed_;
        recipients = [first_, second_, third_];
    }

    function distribute(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 p = IPriceFeed(priceFeed).price();
        if (p == 0) revert InvalidPrice();
        uint256 output = amount * p / 1e18;
        if (output == 0) revert ZeroOutput();
        if (!IERC20(inputToken).transferFrom(msg.sender, address(this), amount)) revert TokenTransferFailed();
        uint256 share = output / 3;
        if (share != 0) {
            if (!IERC20(outputToken).transfer(recipients[0], share)) revert TokenTransferFailed();
            if (!IERC20(outputToken).transfer(recipients[1], share)) revert TokenTransferFailed();
        }
        if (!IERC20(outputToken).transfer(recipients[2], output - 2 * share)) revert TokenTransferFailed();
        emit Distributed(msg.sender, amount, p, output);
    }

    function tokenIn() external view override returns (address) { return inputToken; }
    function tokenOut() external view override returns (address) { return outputToken; }
    function feed() external view override returns (address) { return priceFeed; }
    function recipient(uint256 index) external view override returns (address) {
        if (index >= 3) revert InvalidIndex();
        return recipients[index];
    }
}
