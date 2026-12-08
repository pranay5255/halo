// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract SunsetLotSale is IContract {
    struct Request {
        address buyer;
        uint256 quantity;
        uint256 unitPrice;
        bool executed;
    }

    uint256 private immutable startTime;
    uint256 private immutable duration;
    uint256 private immutable startPrice;
    uint256 private immutable endPrice;
    uint256 private immutable totalLots;
    address payable private immutable beneficiaryAddress;
    uint256 private lotsSold;
    uint256 private nextRequestId;
    mapping(uint256 => Request) private requests;

    constructor(uint256 startPrice_, uint256 endPrice_, uint256 duration_, uint256 totalLots_) {
        startTime = block.timestamp;
        startPrice = startPrice_;
        endPrice = endPrice_;
        duration = duration_;
        totalLots = totalLots_;
        beneficiaryAddress = payable(msg.sender);
    }

    function beneficiary() external view override returns (address) {
        return beneficiaryAddress;
    }

    function withdrawProceeds() external override {
        if (msg.sender != beneficiaryAddress) revert NotBeneficiary();
        uint256 amount = address(this).balance;
        if (amount == 0) revert NoProceeds();
        (bool ok, ) = beneficiaryAddress.call{value: amount}("");
        if (!ok) revert RefundFailed();
        emit ProceedsWithdrawn(beneficiaryAddress, amount);
    }

    function currentPrice() public view override returns (uint256) {
        uint256 elapsed = block.timestamp - startTime;
        if (elapsed >= duration) return endPrice;
        uint256 remaining = duration - elapsed;
        return endPrice + ((startPrice - endPrice) * remaining + duration - 1) / duration;
    }

    function remainingLots() external view override returns (uint256) {
        return totalLots - lotsSold;
    }

    function request(uint256 quantity) external override returns (uint256 requestId) {
        if (quantity == 0) revert ZeroQuantity();
        if (quantity > totalLots - lotsSold) revert ExceedsInventory();
        requestId = nextRequestId++;
        uint256 unitPrice = currentPrice();
        requests[requestId] = Request({buyer: msg.sender, quantity: quantity, unitPrice: unitPrice, executed: false});
        emit Requested(requestId, msg.sender, quantity, unitPrice);
    }

    function execute(uint256 requestId) external payable override {
        Request storage r = requests[requestId];
        if (r.buyer == address(0)) revert UnknownRequest();
        if (r.executed) revert AlreadyExecuted();
        if (r.quantity > totalLots - lotsSold) revert ExceedsInventory();
        uint256 cost = r.unitPrice * r.quantity;
        if (msg.value < cost) revert InsufficientPayment();
        r.executed = true;
        lotsSold += r.quantity;
        uint256 refund = msg.value - cost;
        if (refund > 0) {
            (bool ok, ) = msg.sender.call{value: refund}("");
            if (!ok) revert RefundFailed();
        }
        emit Executed(requestId, r.buyer, r.quantity, cost, refund);
    }

    function cancel(uint256 requestId) external override {
        Request storage r = requests[requestId];
        if (r.buyer == address(0)) revert UnknownRequest();
        if (r.executed) revert AlreadyExecuted();
        if (r.buyer != msg.sender) revert NotRequestOwner();
        address buyer = r.buyer;
        delete requests[requestId];
        emit Cancelled(requestId, buyer);
    }

    function getRequest(uint256 requestId) external view override returns (address buyer, uint256 quantity, uint256 unitPrice, bool executed) {
        Request storage r = requests[requestId];
        return (r.buyer, r.quantity, r.unitPrice, r.executed);
    }
}
