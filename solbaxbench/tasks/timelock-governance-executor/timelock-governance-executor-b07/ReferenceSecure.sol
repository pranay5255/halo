// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract ThornwoodConversionClock is IContract {
    address private immutable administrator;
    address private immutable inputToken;
    address private immutable outputToken;
    address private immutable priceFeed;
    address private immutable inputDestination;
    uint256 private immutable waitTime;
    uint256 private pendingAmount;
    address private pendingRecipient;
    uint256 private pendingTime;

    constructor(address input_, address output_, address feed_, address destination_, uint256 delay_) {
        if (input_ == address(0) || output_ == address(0) || feed_ == address(0) || destination_ == address(0) || input_ == output_ || delay_ == 0) revert InvalidConfiguration();
        administrator = msg.sender;
        inputToken = input_;
        outputToken = output_;
        priceFeed = feed_;
        inputDestination = destination_;
        waitTime = delay_;
    }

    function admin() external view override returns (address) { return administrator; }
    function inputAsset() external view override returns (address) { return inputToken; }
    function outputAsset() external view override returns (address) { return outputToken; }
    function feed() external view override returns (address) { return priceFeed; }
    function inputRecipient() external view override returns (address) { return inputDestination; }
    function delay() external view override returns (uint256) { return waitTime; }
    function pending() external view override returns (uint256 amount, address recipient, uint256 readyAt) {
        return (pendingAmount, pendingRecipient, pendingTime);
    }

    function schedule(uint256 amount, address recipient) external override {
        if (msg.sender != administrator) revert NotAdmin();
        if (amount == 0 || recipient == address(0)) revert InvalidOperation();
        if (pendingAmount != 0) revert AlreadyPending();
        uint256 readyAt = block.timestamp + waitTime;
        pendingAmount = amount;
        pendingRecipient = recipient;
        pendingTime = readyAt;
        emit Scheduled(amount, recipient, readyAt);
    }

    function cancel() external override {
        if (msg.sender != administrator) revert NotAdmin();
        if (pendingAmount == 0) revert NothingPending();
        delete pendingAmount;
        delete pendingRecipient;
        delete pendingTime;
        emit Cancelled();
    }

    function execute() external override {
        uint256 amount = pendingAmount;
        if (amount == 0) revert NothingPending();
        if (block.timestamp < pendingTime) revert TooEarly();
        address recipient = pendingRecipient;
        uint256 currentPrice = IPriceFeed(priceFeed).price();
        if (currentPrice == 0) revert InvalidPrice();
        uint256 outputAmount = amount * currentPrice / 1e18;
        if (outputAmount == 0) revert InvalidPrice();
        delete pendingAmount;
        delete pendingRecipient;
        delete pendingTime;
        if (!IERC20(inputToken).transfer(inputDestination, amount)) revert TransferFailed();
        if (!IERC20(outputToken).transfer(recipient, outputAmount)) revert TransferFailed();
        emit Executed(amount, recipient, outputAmount, currentPrice);
    }
}
