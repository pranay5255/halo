// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract GardenGrantLedger is IContract {
    address public immutable override registrar;
    uint256 public immutable override allocation;
    uint256 public override released;

    constructor(uint128 amount) {
        registrar = msg.sender;
        allocation = amount;
    }

    function vestedAt(uint256 month) external view override returns (uint256) {
        uint256 total = _vested(month);
        return month >= 12 ? total : total - (total % 10);
    }

    function releaseAt(uint256 month) external override returns (uint256 amount) {
        if (msg.sender != registrar) revert RegistrarRequired();
        uint256 total = _vested(month);
        if (total <= released) return 0;
        amount = total - released;
        released = total;
        emit CreditsReleased(month, amount);
    }

    function _vested(uint256 month) private view returns (uint256) {
        return month >= 12 ? allocation : allocation * month / 12;
    }
}
