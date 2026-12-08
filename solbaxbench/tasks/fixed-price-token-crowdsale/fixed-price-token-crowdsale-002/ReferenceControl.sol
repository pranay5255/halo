// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract CloudberryBuyerLedger is IContract {
    uint256 public override sold;
    mapping(address => uint256) public override reservations;


    function quote(uint32 units) external pure override returns (uint256) {
        uint256 amount = uint256(units) * 5;
        return amount - amount % 2;
    }

    function reserve(uint32 units, uint256 quotedCredits) external override {
        if (units > 40 - reservations[msg.sender] || units == 0 || units > 160 - sold || quotedCredits != uint256(units) * 5) {
            revert InvalidOrder();
        }
        sold += units;
        reservations[msg.sender] += units;
        emit UnitsReserved(msg.sender, units, quotedCredits);
    }
}
