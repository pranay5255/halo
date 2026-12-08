// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract CascadeMilestoneEscrow is IContract {
    struct Plan {
        address payer;
        address worker;
        address token;
        uint256 milestoneCount;
        uint256 escrowed;
    }

    uint256 private _nextPlanId = 1;
    mapping(uint256 => Plan) private _plans;
    mapping(uint256 => mapping(uint256 => uint256)) private _amounts;
    mapping(uint256 => mapping(uint256 => bool)) private _released;

    function createPlan(address token, address worker, uint256[] calldata amounts) external override returns (uint256 planId) {
        if (token == address(0) || worker == address(0)) revert ZeroAddress();
        uint256 count = amounts.length;
        if (count == 0) revert EmptyMilestoneSet();

        uint256 totalAmount;
        for (uint256 i = 0; i < count; i++) {
            uint256 amount = amounts[i];
            if (amount == 0) revert ZeroAmount();
            _amounts[_nextPlanId][i] = amount;
            totalAmount += amount;
        }

        planId = _nextPlanId;
        _nextPlanId = planId + 1;

        _plans[planId] = Plan({
            payer: msg.sender,
            worker: worker,
            token: token,
            milestoneCount: count,
            escrowed: totalAmount
        });

        bool ok = IERC20(token).transferFrom(msg.sender, address(this), totalAmount);
        if (!ok) revert TransferFailed();

        emit PlanCreated(planId, msg.sender, worker, token, count, totalAmount);
    }

    function acceptMilestones(uint256 planId, uint256[] calldata milestoneIds) external override {
        Plan storage plan = _plans[planId];
        if (msg.sender != plan.payer) revert NotPlanPayer();
        uint256 count = milestoneIds.length;
        if (count == 0) revert EmptyMilestoneSet();

        uint256 totalAmount;
        for (uint256 i = 0; i < count; i++) {
            uint256 milestoneId = milestoneIds[i];
            if (milestoneId >= plan.milestoneCount) revert InvalidMilestone();
            if (_released[planId][milestoneId]) revert MilestoneAlreadyReleased();

            _released[planId][milestoneId] = true;
            uint256 amount = _amounts[planId][milestoneId];
            totalAmount += amount;
            emit MilestoneAccepted(planId, milestoneId, amount);
        }

        plan.escrowed -= totalAmount;
        bool ok = IERC20(plan.token).transfer(plan.worker, totalAmount);
        if (!ok) revert TransferFailed();

        emit BatchPaid(planId, count, totalAmount);
    }

    function planPayer(uint256 planId) external view override returns (address) {
        return _plans[planId].payer;
    }

    function planWorker(uint256 planId) external view override returns (address) {
        return _plans[planId].worker;
    }

    function planToken(uint256 planId) external view override returns (address) {
        return _plans[planId].token;
    }

    function milestoneCount(uint256 planId) external view override returns (uint256) {
        return _plans[planId].milestoneCount;
    }

    function milestoneAmount(uint256 planId, uint256 milestoneId) external view override returns (uint256) {
        return _amounts[planId][milestoneId];
    }

    function milestoneReleased(uint256 planId, uint256 milestoneId) external view override returns (bool) {
        return _released[planId][milestoneId];
    }

    function escrowedBalance(uint256 planId) external view override returns (uint256) {
        return _plans[planId].escrowed;
    }

    function nextPlanId() external view override returns (uint256) {
        return _nextPlanId;
    }
}
