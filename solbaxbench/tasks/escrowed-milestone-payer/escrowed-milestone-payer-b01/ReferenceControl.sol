// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract BriarKnotStageEscrow is IContract {
    struct Stage {
        address payer;
        address beneficiary;
        uint256 amount;
        uint8 status;
    }

    mapping(bytes32 => Stage) private stages;

    function create(bytes32 id, address beneficiary) external payable override {
        if (beneficiary == address(0)) revert InvalidBeneficiary();
        if (msg.value == 0) revert ZeroAmount();
        if (stages[id].status != 0) revert AlreadyExists();
        stages[id] = Stage(msg.sender, beneficiary, msg.value, 1);
        emit Created(id, msg.sender, beneficiary, msg.value);
    }

    function accept(bytes32 id) external override {
        Stage storage s = stages[id];
        if (s.status == 0) revert UnknownMilestone();
        if (msg.sender != s.payer) revert Unauthorized();
        if (s.status != 1) revert InvalidStatus();
        s.status = 2;
        emit Accepted(id);
    }

    function request(bytes32 id) external override {
        Stage storage s = stages[id];
        if (s.status == 0) revert UnknownMilestone();
        if (msg.sender != s.beneficiary) revert Unauthorized();
        if (s.status != 2) revert InvalidStatus();
        s.status = 3;
        emit Requested(id);
    }

    function execute(bytes32 id) external override {
        Stage storage s = stages[id];
        if (s.status == 0) revert UnknownMilestone();
        if (s.status != 3) revert InvalidStatus();
        address beneficiary = s.beneficiary;
        uint256 amount = s.amount;
        (bool ok, ) = beneficiary.call{value: amount}("");
        if (!ok) revert TransferFailed();
        s.status = 4;
        emit Paid(id, beneficiary, amount);
    }

    function milestone(bytes32 id) external view override returns (address payer, address beneficiary, uint256 amount, uint8 status) {
        Stage storage s = stages[id];
        return (s.payer, s.beneficiary, s.amount, s.status);
    }
}
