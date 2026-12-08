// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract WaverlyDepositStair is IContract {
    IERC20 private immutable tokenAsset;
    mapping(address => uint256) private gross;
    mapping(address => uint256) private credited;
    uint256 private totalGrossAmount;
    uint256 private totalNetAmount;
    uint256 private accruedFees;

    constructor(address token_) {
        if (token_ == address(0)) revert ZeroTokenAddress();
        tokenAsset = IERC20(token_);
    }

    function token() external view override returns (address) {
        return address(tokenAsset);
    }

    function tierOf(address account) public view override returns (uint8) {
        uint256 g = gross[account];
        if (g < 1000e18) return 0;
        if (g < 10000e18) return 1;
        return 2;
    }

    function feeBps(uint8 tier) public pure override returns (uint256) {
        if (tier == 0) return 50;
        if (tier == 1) return 25;
        return 10;
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint8 tier = tierOf(msg.sender);
        uint256 bps = feeBps(tier);
        uint256 fee = amount * bps / 10000;
        uint256 net = amount - fee;

        if (address(tokenAsset).code.length == 0) revert NoTokenCode();
        (bool ok, bytes memory data) = address(tokenAsset).call(
            abi.encodeWithSelector(IERC20.transferFrom.selector, msg.sender, address(this), amount)
        );
        if (!ok) revert TransferFailed();
        if (data.length > 0) {
            bool transferred = abi.decode(data, (bool));
            if (!transferred) revert TransferFailed();
        }

        gross[msg.sender] += amount;
        credited[msg.sender] += net;
        totalGrossAmount += amount;
        totalNetAmount += net;
        accruedFees += fee;
        emit Deposited(msg.sender, amount, fee, net, tier);
    }

    function balanceOf(address account) external view override returns (uint256) {
        return credited[account];
    }

    function grossDepositedOf(address account) external view override returns (uint256) {
        return gross[account];
    }

    function totalGross() external view override returns (uint256) {
        return totalGrossAmount;
    }

    function totalNet() external view override returns (uint256) {
        return totalNetAmount;
    }

    function feeAccrued() external view override returns (uint256) {
        return accruedFees;
    }
}
