// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract MoonkiteWindowLedger is IContract {
    uint256 public override sold;
    mapping(address => uint256) public override reservations;
    uint256 private immutable openedAt = block.timestamp + 60;

    function quote(uint32 units) external pure override returns (uint256) {
        uint256 amount = uint256(units) * 7;
        return amount - amount % 2;
    }

    function reserve(uint32 units, uint256 quotedCredits) external override {
        if (block.timestamp < openedAt || block.timestamp >= openedAt + 60 || units == 0 || units > 180 - sold || quotedCredits != uint256(units) * 7) {
            revert InvalidOrder();
        }
        sold += units;
        reservations[msg.sender] += units;
        emit UnitsReserved(msg.sender, units, quotedCredits);
    }
}
