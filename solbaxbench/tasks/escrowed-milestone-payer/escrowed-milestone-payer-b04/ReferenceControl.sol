// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract FennelMilestoneEscrow is IContract {
    struct Stage {
        address beneficiary;
        uint256 amount;
        bool accepted;
        bool paid;
    }

    address private immutable administrator;
    address private currentOperator;
    mapping(uint256 => Stage) private stages;

    constructor(address initialOperator) {
        if (initialOperator == address(0)) revert ZeroAddress();
        administrator = msg.sender;
        currentOperator = initialOperator;
    }

    function admin() external view override returns (address) {
        return administrator;
    }

    function operator() external view override returns (address) {
        return currentOperator;
    }

    function setOperator(address next) external override {
        if (msg.sender != administrator) revert Unauthorized();
        if (next == address(0)) revert ZeroAddress();
        currentOperator = next;
        emit OperatorSet(next);
    }

    function fund(uint256 id, address beneficiary) external payable override {
        if (msg.sender != administrator) revert Unauthorized();
        if (beneficiary == address(0)) revert ZeroAddress();
        if (msg.value == 0) revert ZeroAmount();
        if (stages[id].beneficiary != address(0)) revert AlreadyExists();
        stages[id] = Stage(beneficiary, msg.value, false, false);
        emit Funded(id, beneficiary, msg.value);
    }

    function accept(uint256 id) external override {
        if (msg.sender != currentOperator) revert Unauthorized();
        Stage storage stage = stages[id];
        if (stage.beneficiary == address(0)) revert NotFound();
        if (stage.accepted) revert AlreadyAccepted();
        stage.accepted = true;
        emit Accepted(id);
    }

    function collect(uint256 id) external override {
        Stage storage stage = stages[id];
        address beneficiary = stage.beneficiary;
        if (beneficiary == address(0)) revert NotFound();
        if (msg.sender != beneficiary) revert Unauthorized();
        if (!stage.accepted) revert NotAccepted();
        if (stage.paid) revert AlreadyPaid();
        uint256 amount = stage.amount;
        (bool ok, ) = beneficiary.call{value: amount}("");
        if (!ok) revert TransferFailed();
        stage.paid = true;
        emit Collected(id, beneficiary, amount);
    }

    function milestone(uint256 id) external view override returns (address beneficiary, uint256 amount, bool accepted, bool paid) {
        Stage storage stage = stages[id];
        return (stage.beneficiary, stage.amount, stage.accepted, stage.paid);
    }
}
