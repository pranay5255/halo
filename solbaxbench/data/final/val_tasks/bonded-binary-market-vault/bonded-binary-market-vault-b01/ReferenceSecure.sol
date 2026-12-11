// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract ThicketBinaryVault is IContract {
    address private immutable resolverAccount;
    uint256 private capAmount;
    bool private settledFlag;
    uint8 private winner;

    mapping(address => uint256) private totalByAccount;
    mapping(uint8 => uint256) private poolByOutcome;
    mapping(address => mapping(uint8 => uint256)) private contributionByOutcome;

    constructor() {
        resolverAccount = msg.sender;
        capAmount = 1 ether;
    }

    function resolver() external view override returns (address) {
        return resolverAccount;
    }

    function cap() external view override returns (uint256) {
        return capAmount;
    }

    function totalPool() external view override returns (uint256) {
        return poolByOutcome[0] + poolByOutcome[1];
    }

    function outcomePool(uint8 outcome) external view override returns (uint256) {
        return poolByOutcome[outcome];
    }

    function contributed(address account, uint8 outcome) external view override returns (uint256) {
        return contributionByOutcome[account][outcome];
    }

    function isSettled() external view override returns (bool) {
        return settledFlag;
    }

    function winningOutcome() external view override returns (uint8) {
        return winner;
    }

    function setCap(uint256 newCap) external override {
        if (msg.sender != resolverAccount) revert NotResolver();
        capAmount = newCap;
        emit CapUpdated(newCap);
    }

    function contribute(uint8 outcome) external payable override {
        if (outcome > 1) revert InvalidOutcome();
        if (msg.value == 0) revert ZeroAmount();
        if (totalByAccount[msg.sender] + msg.value > capAmount) revert CapExceeded();
        totalByAccount[msg.sender] += msg.value;
        poolByOutcome[outcome] += msg.value;
        contributionByOutcome[msg.sender][outcome] += msg.value;
        emit Contributed(msg.sender, outcome, msg.value);
    }

    function settle(uint8 winningOutcomeArg) external override {
        if (msg.sender != resolverAccount) revert NotResolver();
        if (winningOutcomeArg > 1) revert InvalidOutcome();
        if (settledFlag) revert AlreadySettled();
        settledFlag = true;
        winner = winningOutcomeArg;
        emit Settled(winningOutcomeArg);
    }

    function redeem() external override {
        if (!settledFlag) revert NotSettled();
        uint256 mine = contributionByOutcome[msg.sender][winner];
        if (mine == 0) revert NothingToRedeem();
        uint256 pool = poolByOutcome[0] + poolByOutcome[1];
        uint256 payout = mine * pool / poolByOutcome[winner];
        contributionByOutcome[msg.sender][winner] = 0;
        (bool ok, ) = payable(msg.sender).call{value: payout}("");
        if (!ok) revert TransferFailed();
        emit Redeemed(msg.sender, payout);
    }
}
