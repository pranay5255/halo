// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract DescendingTicketLedger is IContract {
    uint64 private immutable openingPrice;
    uint64 private immutable floorPrice;
    uint64 private immutable duration;
    uint256 private immutable startTime;
    uint32 public override remaining;
    uint256 public override totalQuoted;
    mapping(address => uint256) public override reserved;

    constructor(uint64 opening, uint64 floor, uint64 secondsToFloor, uint32 capacity) {
        if (secondsToFloor == 0 || floor > opening) revert InvalidSchedule();
        openingPrice = opening;
        floorPrice = floor;
        duration = secondsToFloor;
        startTime = block.timestamp;
        remaining = capacity;
    }

    function unitPrice() external view override returns (uint256) {
        uint256 price = _price();
        return price - price % 2;
    }

    function reserve(uint32 units) external override returns (uint256 quotedTotal) {
        if (units == 0 || units > remaining) revert InvalidQuantity();
        remaining -= units;
        reserved[msg.sender] += units;
        quotedTotal = uint256(units) * _price();
        totalQuoted += quotedTotal;
        emit TicketsReserved(msg.sender, units, quotedTotal);
    }

    function _price() private view returns (uint256) {
        uint256 elapsed = block.timestamp - startTime;
        if (elapsed >= duration) return floorPrice;
        return openingPrice - uint256(openingPrice - floorPrice) * elapsed / duration;
    }
}
