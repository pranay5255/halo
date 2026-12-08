// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract SorrelMilestoneEscrow is IContract {
    uint256 private constant CAP = 10 ether;

    address private immutable _client;
    address private immutable _payee;

    mapping(address => uint256) private _contributed;
    uint256[] private _amounts;
    mapping(uint256 => bool) private _approved;
    mapping(uint256 => bool) private _released;
    uint256 private _totalContributed;
    uint256 private _totalReleased;

    constructor(address payee_) {
        if (payee_ == address(0)) revert ZeroAddress();
        _client = msg.sender;
        _payee = payee_;
    }

    function contribute() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        if (_contributed[msg.sender] + msg.value > CAP) revert ContributionCapExceeded();
        _contributed[msg.sender] += msg.value;
        _totalContributed += msg.value;
        emit ContributionReceived(msg.sender, msg.value);
    }

    function addMilestone(uint256 amount) external override returns (uint256 milestoneId) {
        if (msg.sender != _client) revert NotClient();
        if (amount == 0) revert ZeroAmount();
        milestoneId = _amounts.length;
        _amounts.push(amount);
        emit MilestoneAdded(milestoneId, amount);
    }

    function approveMilestone(uint256 milestoneId) external override {
        if (msg.sender != _client) revert NotClient();
        if (milestoneId >= _amounts.length) revert MilestoneNotFound();
        if (_approved[milestoneId]) revert MilestoneAlreadyApproved();
        _approved[milestoneId] = true;
        emit MilestoneApproved(milestoneId);
    }

    function releaseMilestone(uint256 milestoneId) external override {
        if (milestoneId >= _amounts.length) revert MilestoneNotFound();
        if (!_approved[milestoneId]) revert MilestoneNotApproved();
        if (_released[milestoneId]) revert MilestoneAlreadyReleased();
        uint256 amount = _amounts[milestoneId];
        (bool ok, ) = _payee.call{value: amount}("");
        if (!ok) revert TransferFailed();
        _released[milestoneId] = true;
        _totalReleased += amount;
        emit MilestoneReleased(milestoneId, _payee, amount);
    }

    function refund() external override {
        if (msg.sender != _client) revert NotClient();
        uint256 remaining = _totalContributed - _totalReleased;
        if (remaining == 0) revert NothingToRefund();
        _totalContributed = 0;
        _totalReleased = 0;
        (bool ok, ) = _client.call{value: remaining}("");
        if (!ok) revert TransferFailed();
        emit Refunded(_client, remaining);
    }

    function client() external view override returns (address) {
        return _client;
    }

    function payee() external view override returns (address) {
        return _payee;
    }

    function contributionCap() external view override returns (uint256) {
        return CAP;
    }

    function contributedOf(address account) external view override returns (uint256) {
        return _contributed[account];
    }

    function milestoneCount() external view override returns (uint256) {
        return _amounts.length;
    }

    function milestoneAmount(uint256 milestoneId) external view override returns (uint256) {
        if (milestoneId >= _amounts.length) revert MilestoneNotFound();
        return _amounts[milestoneId];
    }

    function milestoneApproved(uint256 milestoneId) external view override returns (bool) {
        return _approved[milestoneId];
    }

    function milestoneReleased(uint256 milestoneId) external view override returns (bool) {
        return _released[milestoneId];
    }

    function totalContributed() external view override returns (uint256) {
        return _totalContributed;
    }

    function totalReleased() external view override returns (uint256) {
        return _totalReleased;
    }
}
