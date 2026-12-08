// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract HeliotropeVestingExchange is IContract {
    address private immutable administrator;
    IERC20 private immutable source;
    IERC20 private immutable payout;
    address private immutable beneficiary;
    address private immutable liquidityRecipient;
    uint256 private immutable allocation;
    uint256 private immutable start;
    uint256 private immutable duration;
    uint256 private immutable end;
    address private currentFeed;
    uint256 private releasedUnits;

    constructor(address source_, address payout_, address beneficiary_, address liquidityRecipient_, address feed_, uint256 allocation_, uint256 start_, uint256 duration_) {
        if (source_ == address(0) || payout_ == address(0) || source_ == payout_ || beneficiary_ == address(0) || liquidityRecipient_ == address(0) || feed_ == address(0) || allocation_ == 0 || duration_ == 0) revert InvalidConfiguration();
        administrator = msg.sender;
        source = IERC20(source_);
        payout = IERC20(payout_);
        beneficiary = beneficiary_;
        liquidityRecipient = liquidityRecipient_;
        currentFeed = feed_;
        allocation = allocation_;
        start = start_;
        duration = duration_;
        end = start_ + duration_;
    }

    function admin() external view override returns (address) { return administrator; }
    function feed() external view override returns (address) { return currentFeed; }
    function released() external view override returns (uint256) { return releasedUnits; }

    function vested() external view override returns (uint256) { return vestedUnits(); }

    function vestedUnits() private view returns (uint256) {
        if (block.timestamp <= start) return 0;
        if (block.timestamp >= end) return allocation;
        return allocation * (block.timestamp - start) / duration;
    }

    function setFeed(address next) external override {
        if (msg.sender != administrator) revert NotAdmin();
        if (next == address(0)) revert InvalidConfiguration();
        currentFeed = next;
        emit FeedChanged(next);
    }

    function release(uint256 amount) external override {
        if (msg.sender != beneficiary) revert NotBeneficiary();
        if (amount == 0 || amount > vestedUnits() - releasedUnits) revert InvalidAmount();
        uint256 rate = IPriceFeed(currentFeed).price();
        if (rate == 0) revert InvalidPrice();
        uint256 payment = amount * rate / 1e18;
        if (payment == 0) revert InvalidPrice();
        releasedUnits += amount;
        if (!source.transfer(liquidityRecipient, amount)) revert TransferFailed();
        if (!payout.transfer(beneficiary, payment)) revert TransferFailed();
        emit Released(beneficiary, amount, payment);
    }
}
