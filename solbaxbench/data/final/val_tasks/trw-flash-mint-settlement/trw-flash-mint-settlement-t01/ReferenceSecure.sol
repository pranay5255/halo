// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IFlashLoanReceiver} from "./IContract.sol";

contract CopperBeechFlashMinter is IContract {
    address private immutable tokenAddr;
    uint256 private immutable cap;
    uint256 private immutable feeRate;

    constructor(address token_, uint256 perAccountCap_, uint256 feeBps_) {
        tokenAddr = token_;
        cap = perAccountCap_;
        feeRate = feeBps_;
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        (bool ok) = IERC20(tokenAddr).transferFrom(msg.sender, address(this), amount);
        if (!ok) revert TransferFailed();
        emit Deposited(msg.sender, amount);
    }

    function flashLoan(uint256 amount, bytes calldata data) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > cap) revert CapExceeded(amount, cap);
        uint256 fee = (amount * feeRate) / 10000;
        (bool sent) = IERC20(tokenAddr).transfer(msg.sender, amount);
        if (!sent) revert TransferFailed();
        IFlashLoanReceiver(msg.sender).onFlashLoan(msg.sender, amount, fee, data);
        (bool repaid) = IERC20(tokenAddr).transferFrom(msg.sender, address(this), amount + fee);
        if (!repaid) revert RepaymentFailed();
        emit FlashLoaned(msg.sender, amount, fee);
    }

    function token() external view override returns (address) {
        return tokenAddr;
    }

    function perAccountCap() external view override returns (uint256) {
        return cap;
    }

    function feeBps() external view override returns (uint256) {
        return feeRate;
    }

    function available() external view override returns (uint256) {
        return IERC20(tokenAddr).balanceOf(address(this));
    }
}
