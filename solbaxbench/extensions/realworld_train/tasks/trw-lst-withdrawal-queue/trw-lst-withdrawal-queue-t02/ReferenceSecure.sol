// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract HazelwoodExitQueue is IContract {
    uint256 private constant RATE_SCALE = 1e18;
    uint256 private constant MAX_ENTRIES_PER_CALL = 16;

    struct Request {
        address account;
        uint256 shares;
    }

    Request[] private requests;
    uint256 private head;
    uint256 private tail;
    uint256 private epochRate;
    uint256 private slashedTotal;
    uint256 private pendingClaims;
    uint256 private totalShares;
    mapping(address => uint256) private shareBalances;
    mapping(address => uint256) private claimable;

    constructor() {
        epochRate = RATE_SCALE;
    }

    function stake() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        uint256 shares = msg.value * RATE_SCALE / epochRate;
        shareBalances[msg.sender] += shares;
        totalShares += shares;
        emit Staked(msg.sender, shares);
    }

    function requestExit(uint256 shares) external override {
        if (shares == 0) revert ZeroShares();
        if (shares > shareBalances[msg.sender]) revert InsufficientShares();
        shareBalances[msg.sender] -= shares;
        totalShares -= shares;
        requests.push(Request(msg.sender, shares));
        tail = requests.length;
        pendingClaims += shares;
        emit ExitRequested(tail - 1, msg.sender, shares);
    }

    function settleEpoch(uint256 newRate) external override {
        if (newRate == 0) revert RateIsZero();
        epochRate = newRate;
        emit EpochSettled(newRate);
    }

    function recordSlash(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > address(this).balance) revert SlashExceedsPool();
        slashedTotal += amount;
        emit SlashRecorded(amount);
    }

    function executeExits(uint256 maxEntries) external override {
        if (maxEntries == 0) revert ZeroEntries();
        if (head == tail) revert QueueEmpty();
        uint256 cap = maxEntries < MAX_ENTRIES_PER_CALL ? maxEntries : MAX_ENTRIES_PER_CALL;
        uint256 settled = 0;
        while (settled < cap && head < tail) {
            uint256 idx = head;
            Request storage r = requests[idx];
            uint256 payout = r.shares * epochRate / RATE_SCALE;
            pendingClaims -= r.shares;
            head = idx + 1;
            settled++;
            (bool ok, ) = r.account.call{value: payout}("");
            if (ok) {
                emit ExitExecuted(idx, r.account, r.shares, payout);
            } else {
                claimable[r.account] += payout;
                emit ExitCredited(idx, r.account, payout);
            }
        }
    }

    function claim() external override {
        uint256 amount = claimable[msg.sender];
        if (amount == 0) revert NothingToClaim();
        claimable[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Claimed(msg.sender, amount);
    }

    function sharesOf(address account) external view override returns (uint256) {
        return shareBalances[account];
    }

    function claimableOf(address account) external view override returns (uint256) {
        return claimable[account];
    }

    function queueLength() external view override returns (uint256) {
        return tail - head;
    }

    function currentRate() external view override returns (uint256) {
        return epochRate;
    }

    function totalSlashed() external view override returns (uint256) {
        return slashedTotal;
    }

    function pendingExitShares() external view override returns (uint256) {
        return pendingClaims;
    }
}
