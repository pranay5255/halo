// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IHookToken} from "./IContract.sol";

contract BrackenHookPool is IContract {
    struct Request {
        uint256 amount;
        uint256 unlockAt;
        bool executed;
    }

    IHookToken private immutable hookToken;
    uint256 private immutable lockDelay;
    mapping(address => uint256) private balances;
    mapping(bytes32 => Request) private supplyRequests;
    mapping(bytes32 => Request) private withdrawRequests;
    uint256 private total;
    uint256 private nonce;

    constructor(address token_, uint256 delay_) {
        hookToken = IHookToken(token_);
        lockDelay = delay_;
    }

    function token() external view override returns (address) {
        return address(hookToken);
    }

    function delay() external view override returns (uint256) {
        return lockDelay;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function totalDeposited() external view override returns (uint256) {
        return total;
    }

    function supplyRequest(bytes32 id) external view override returns (uint256 amount, uint256 unlockAt, bool executed) {
        Request storage r = supplyRequests[id];
        return (r.amount, r.unlockAt, r.executed);
    }

    function withdrawRequest(bytes32 id) external view override returns (uint256 amount, uint256 unlockAt, bool executed) {
        Request storage r = withdrawRequests[id];
        return (r.amount, r.unlockAt, r.executed);
    }

    function requestSupply(uint256 amount) external override returns (bytes32 id) {
        if (amount == 0) revert ZeroAmount();
        id = keccak256(abi.encodePacked(msg.sender, amount, block.timestamp, nonce));
        nonce += 1;
        supplyRequests[id] = Request({amount: amount, unlockAt: block.timestamp + lockDelay, executed: false});
        emit SupplyRequested(id, msg.sender, amount, block.timestamp + lockDelay);
    }

    function requestWithdraw(uint256 amount) external override returns (bytes32 id) {
        if (amount == 0) revert ZeroAmount();
        if (amount > balances[msg.sender]) revert InsufficientBalance();
        id = keccak256(abi.encodePacked(msg.sender, amount, block.timestamp, nonce, "withdraw"));
        nonce += 1;
        withdrawRequests[id] = Request({amount: amount, unlockAt: block.timestamp + lockDelay, executed: false});
        emit WithdrawRequested(id, msg.sender, amount, block.timestamp + lockDelay);
    }

    function executeSupply(bytes32 id) external override {
        Request storage r = supplyRequests[id];
        if (r.amount == 0) revert UnknownRequest();
        if (r.executed) revert RequestAlreadyExecuted();
        if (block.timestamp < r.unlockAt) revert DelayNotElapsed();
        bool ok = hookToken.transferFrom(msg.sender, address(this), r.amount);
        if (!ok) revert TransferFailed();
        r.executed = true;
        balances[msg.sender] += r.amount;
        total += r.amount;
        emit SupplyExecuted(id, msg.sender, r.amount);
    }

    function executeWithdraw(bytes32 id) external override {
        Request storage r = withdrawRequests[id];
        if (r.amount == 0) revert UnknownRequest();
        if (r.executed) revert RequestAlreadyExecuted();
        if (block.timestamp < r.unlockAt) revert DelayNotElapsed();
        if (r.amount > balances[msg.sender]) revert InsufficientBalance();
        if (r.amount > hookToken.balanceOf(address(this))) revert InsufficientBalance();
        r.executed = true;
        balances[msg.sender] -= r.amount;
        total -= r.amount;
        emit WithdrawExecuted(id, msg.sender, r.amount);
        bool ok = hookToken.transfer(msg.sender, r.amount);
        if (!ok) revert TransferFailed();
    }

    function onHookTransfer(address, address, uint256) external override returns (bytes4) {
        if (msg.sender != address(hookToken)) revert NotToken();
        return bytes4(keccak256("onHookTransfer(address,address,uint256)"));
    }
}
