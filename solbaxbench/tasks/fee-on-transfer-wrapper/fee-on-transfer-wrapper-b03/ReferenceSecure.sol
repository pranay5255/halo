// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract TieredParcelWrapper is IContract {
    IERC20 private immutable assetToken;
    mapping(address => uint256) private units;
    uint256 private supply;

    constructor(address asset_) {
        assetToken = IERC20(asset_);
    }

    function asset() external view override returns (address) {
        return address(assetToken);
    }

    function totalUnits() external view override returns (uint256) {
        return supply;
    }

    function unitBalance(address account) external view override returns (uint256) {
        return units[account];
    }

    function wrapFor(address recipient, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (recipient == address(0)) revert ZeroAddress();

        uint256 beforeBal = assetToken.balanceOf(address(this));
        if (!assetToken.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        uint256 afterBal = assetToken.balanceOf(address(this));
        uint256 minted = afterBal - beforeBal;

        units[recipient] += minted;
        supply += minted;

        emit Wrapped(msg.sender, recipient, amount, minted);
    }

    function unwrapTo(address recipient, uint256 unitsToBurn) external override {
        if (unitsToBurn == 0) revert ZeroAmount();
        if (recipient == address(0)) revert ZeroAddress();
        if (units[msg.sender] < unitsToBurn) revert UnitsTooLow();

        units[msg.sender] -= unitsToBurn;
        supply -= unitsToBurn;

        if (!assetToken.transfer(recipient, unitsToBurn)) revert TransferFailed();

        emit Unwrapped(msg.sender, recipient, unitsToBurn, unitsToBurn);
    }
}
