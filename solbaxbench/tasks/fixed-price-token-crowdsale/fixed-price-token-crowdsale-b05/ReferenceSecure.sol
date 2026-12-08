// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract TopazOperatorTokenSale is IContract {
    address private immutable tokenAddress;
    address private immutable administrator;
    address private operatorAddress;
    uint256 private immutable unitPrice;
    uint256 private immutable saleCap;
    bool private isOpen;
    uint256 private soldUnits;
    uint256 private creditedProceeds;

    constructor(address token_, address operator_, uint256 price_, uint256 cap_) {
        if (token_ == address(0) || operator_ == address(0)) revert InvalidAddress();
        if (price_ == 0 || cap_ == 0) revert InvalidTerms();
        tokenAddress = token_;
        administrator = msg.sender;
        operatorAddress = operator_;
        unitPrice = price_;
        saleCap = cap_;
    }

    function terms() external view override returns (address token, address admin, address operator, uint256 price, uint256 cap, bool open) {
        return (tokenAddress, administrator, operatorAddress, unitPrice, saleCap, isOpen);
    }

    function totals() external view override returns (uint256 sold, uint256 proceeds) {
        return (soldUnits, creditedProceeds);
    }

    function quote(uint256 payment) public view override returns (uint256) {
        if (payment > type(uint256).max / 1000) revert AmountTooLarge();
        uint256 scaled = payment * 1000;
        uint256 price = unitPrice;
        return scaled / price;
    }

    function setOperator(address next) external override {
        if (msg.sender != administrator) revert Unauthorized();
        if (next == address(0)) revert InvalidAddress();
        operatorAddress = next;
        emit OperatorSet(next);
    }

    function setOpen(bool status) external override {
        if (msg.sender != operatorAddress) revert Unauthorized();
        isOpen = status;
        emit OpenSet(status);
    }

    function buy() external payable override {
        if (!isOpen) revert Closed();
        if (msg.value == 0) revert ZeroAmount();
        uint256 units = quote(msg.value);
        if (units == 0) revert ZeroAmount();
        if (units > saleCap - soldUnits) revert CapExceeded();
        soldUnits += units;
        creditedProceeds += msg.value;
        if (!IERC20(tokenAddress).transfer(msg.sender, units)) revert TransferFailed();
        emit Purchased(msg.sender, msg.value, units);
    }

    function withdraw(address payable recipient, uint256 amount) external override {
        if (msg.sender != administrator) revert Unauthorized();
        if (recipient == address(0)) revert InvalidAddress();
        if (amount == 0) revert ZeroAmount();
        if (amount > creditedProceeds) revert InsufficientFunds();
        creditedProceeds -= amount;
        (bool ok,) = recipient.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit ProceedsWithdrawn(recipient, amount);
    }
}
