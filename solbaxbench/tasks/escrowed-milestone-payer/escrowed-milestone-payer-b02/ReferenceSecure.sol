// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract WillowStageEscrow is IContract {
    struct Stage {
        uint256 amount;
        uint8 status;
    }

    address private immutable clientAccount;
    address payable private immutable payeeAccount;
    mapping(uint256 => Stage) private stages;

    constructor(address payable recipient) {
        if (recipient == address(0)) revert ZeroAddress();
        clientAccount = msg.sender;
        payeeAccount = recipient;
    }

    function client() external view override returns (address) {
        return clientAccount;
    }

    function payee() external view override returns (address) {
        return payeeAccount;
    }

    function milestone(uint256 id) external view override returns (uint256 amount, uint8 status) {
        Stage storage stage = stages[id];
        return (stage.amount, stage.status);
    }

    function fund(uint256 id) external payable override {
        if (msg.sender != clientAccount) revert NotClient();
        if (msg.value == 0) revert ZeroAmount();
        Stage storage stage = stages[id];
        if (stage.status != 0) revert WrongStatus();
        stage.amount = msg.value;
        stage.status = 1;
        emit Funded(id, msg.value);
    }

    function request(uint256 id) external override {
        if (msg.sender != payeeAccount) revert NotPayee();
        Stage storage stage = stages[id];
        if (stage.status != 1) revert WrongStatus();
        stage.status = 2;
        emit Requested(id);
    }

    function execute(uint256 id) external override {
        if (msg.sender != clientAccount) revert NotClient();
        Stage storage stage = stages[id];
        if (stage.status != 2) revert WrongStatus();
        stage.status = 3;
        uint256 amount = stage.amount;
        (bool ok, ) = payeeAccount.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Paid(id, payeeAccount, amount);
    }
}
