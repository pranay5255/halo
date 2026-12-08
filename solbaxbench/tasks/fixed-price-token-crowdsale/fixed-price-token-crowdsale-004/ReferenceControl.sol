// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract PebblePressReservations is IContract {
    uint256 public override sold;
    mapping(address => uint256) public override reservations;
    address private immutable manager = msg.sender;
    bool public override paused;
    function setPaused(bool value) external override {
        if (msg.sender != manager) revert ManagerRequired();
        if (paused == value) return;
        paused = value;
        emit PauseChanged(value);
    }

    function quote(uint32 units) external pure override returns (uint256) {
        uint256 amount = uint256(units) * 9;
        return amount - amount % 2;
    }

    function reserve(uint32 units, uint256 quotedCredits) external override {
        if (paused || units == 0 || units > 200 - sold || quotedCredits != uint256(units) * 9) {
            revert InvalidOrder();
        }
        sold += units;
        reservations[msg.sender] += units;
        emit UnitsReserved(msg.sender, units, quotedCredits);
    }
}
