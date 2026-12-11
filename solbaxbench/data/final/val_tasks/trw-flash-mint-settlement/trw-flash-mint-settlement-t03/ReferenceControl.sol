// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IFlashMintReceiver} from "./IContract.sol";

contract HazelFlashMintDesk is IContract {
    IERC20 private token;
    address private treasury;
    address private owner;
    uint64 private delay;
    uint256 private feeBps;
    bool private paused;
    uint256 private feePool;
    bool private flashActive;

    struct Request {
        uint256 amount;
        uint64 executableAt;
    }

    mapping(address => Request) private requests;

    constructor(address token_, address treasury_, uint64 delay_, uint256 feeBps_) {
        if (feeBps_ > 500) revert FeeTooHigh();
        token = IERC20(token_);
        treasury = treasury_;
        owner = msg.sender;
        delay = delay_;
        feeBps = feeBps_;
    }

    function requestFlash(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (paused) revert Paused();
        if (requests[msg.sender].amount != 0) revert RequestPending();
        uint64 executableAt = uint64(block.timestamp) + delay;
        requests[msg.sender] = Request(amount, executableAt);
        emit FlashRequested(msg.sender, amount, executableAt);
    }

    function cancelRequest() external override {
        if (requests[msg.sender].amount == 0) revert NoRequest();
        delete requests[msg.sender];
        emit RequestCancelled(msg.sender);
    }

    function executeFlash() external override {
        Request storage req = requests[msg.sender];
        if (req.amount == 0) revert NoRequest();
        if (paused) revert Paused();
        if (block.timestamp < req.executableAt) revert TooEarly(req.executableAt);
        if (flashActive) revert FlashBusy();
        uint256 amount = req.amount;
        uint256 fee = (amount * feeBps) / 10000;
        uint256 baseline = token.balanceOf(address(this));
        delete requests[msg.sender];
        if (!token.transfer(msg.sender, amount)) revert TransferFailed();
        IFlashMintReceiver(msg.sender).onFlashMint(amount, fee);
        flashActive = true;
        uint256 returned = token.balanceOf(address(this));
        if (returned < baseline + fee) revert InsufficientRepayment(baseline + fee - returned);
        feePool += fee;
        flashActive = false;
        emit FlashSettled(msg.sender, amount, fee);
    }

    function sweepFees() external override {
        if (msg.sender != owner) revert NotOwner();
        uint256 amount = feePool;
        if (amount == 0) revert ZeroAmount();
        feePool = 0;
        if (!token.transfer(treasury, amount)) revert TransferFailed();
        emit FeesSwept(treasury, amount);
    }

    function setPaused(bool value) external override {
        if (msg.sender != owner) revert NotOwner();
        paused = value;
        emit PauseChanged(value);
    }

    function pendingRequest(address account) external view override returns (uint256 amount, uint64 executableAt) {
        Request storage req = requests[account];
        return (req.amount, req.executableAt);
    }

    function flashFee(uint256 amount) external view override returns (uint256) {
        return (amount * feeBps) / 10000;
    }

    function feeBalance() external view override returns (uint256) {
        return feePool;
    }
}
