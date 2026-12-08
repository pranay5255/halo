// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IFlashBorrower} from "./IContract.sol";

contract PinecrestFlashDesk is IContract {
    address private immutable asset;
    mapping(address => uint256) private requests;
    bool private active;

    constructor(address token_) {
        if (token_ == address(0)) revert InvalidToken();
        asset = token_;
    }

    function token() external view override returns (address) {
        return asset;
    }

    function pending(address account) external view override returns (uint256) {
        return requests[account];
    }

    function request(uint256 amount) external override {
        if (active) revert Busy();
        if (amount == 0) revert ZeroAmount();
        if (requests[msg.sender] != 0) revert PendingRequest();
        requests[msg.sender] = amount;
        emit Requested(msg.sender, amount);
    }

    function execute() external override {
        if (active) revert Busy();
        uint256 amount = requests[msg.sender];
        if (amount == 0) revert NoRequest();
        uint256 fee = amount / 100 + (amount % 100 == 0 ? 0 : 1);
        uint256 due = amount + fee;
        delete requests[msg.sender];
        active = true;
        if (!IERC20(asset).transfer(msg.sender, amount)) revert TokenFailure();
        IFlashBorrower(msg.sender).onFlashLoan(asset, amount, fee);
        if (!IERC20(asset).transferFrom(msg.sender, address(this), due)) revert TokenFailure();
        active = false;
        emit Executed(msg.sender, amount, fee);
    }
}
