// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract TidewaterSponsorDesk is IContract {
    IERC20 private immutable depositToken;
    address private immutable operatorAddr;
    uint256 private immutable accountCap;

    mapping(address => uint256) private ledger;
    uint256 private spent;
    bool private pausedFlag;

    constructor(address token_, address operator_, uint256 cap) {
        depositToken = IERC20(token_);
        operatorAddr = operator_;
        accountCap = cap;
    }

    function token() external view override returns (address) {
        return address(depositToken);
    }

    function operator() external view override returns (address) {
        return operatorAddr;
    }

    function perAccountCap() external view override returns (uint256) {
        return accountCap;
    }

    function depositOf(address sponsor) external view override returns (uint256) {
        return ledger[sponsor];
    }

    function spentTotal() external view override returns (uint256) {
        return spent;
    }

    function isPaused() external view override returns (bool) {
        return pausedFlag;
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (pausedFlag) revert Paused();
        uint256 before = depositToken.balanceOf(address(this));
        if (!depositToken.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        uint256 received = depositToken.balanceOf(address(this)) - before;
        uint256 updated = ledger[msg.sender] + received;
        if (updated > accountCap) revert CapExceeded();
        ledger[msg.sender] = updated;
        emit Deposited(msg.sender, amount, received);
    }

    function payFor(
        address account,
        uint256 charge,
        uint256 validUntil,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external override {
        if (pausedFlag) revert Paused();
        if (charge == 0) revert ZeroAmount();
        if (block.timestamp > validUntil) revert ExpiredAuthorization();
        bytes32 digest = keccak256(abi.encode(address(this), account, charge, validUntil));
        if (ecrecover(digest, v, r, s) != operatorAddr) revert InvalidSigner();
        if (charge > ledger[account]) revert InsufficientDeposit();
        ledger[account] -= charge;
        spent += charge;
        if (!depositToken.transfer(msg.sender, charge)) revert TransferFailed();
        emit Sponsored(account, msg.sender, charge);
    }

    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > ledger[msg.sender]) revert InsufficientDeposit();
        ledger[msg.sender] -= amount;
        if (!depositToken.transfer(msg.sender, amount)) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }

    function setPaused(bool flag) external override {
        if (msg.sender != operatorAddr) revert NotOperator();
        pausedFlag = flag;
        emit PauseSet(flag);
    }
}
