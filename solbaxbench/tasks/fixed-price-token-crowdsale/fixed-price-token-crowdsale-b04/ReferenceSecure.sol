// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20SaleToken} from "./IContract.sol";

contract PinecrestTokenSale is IContract {
    address private immutable adminAccount;
    address private operatorAccount;
    address private immutable tokenAccount;
    uint256 private immutable unitPrice;
    uint256 private immutable saleCap;
    uint256 private unitsSold;
    bool private saleOpen;

    constructor(address token_, uint256 price_, uint256 cap_, address operator_) {
        if (token_ == address(0) || operator_ == address(0) || price_ == 0 || cap_ == 0) revert InvalidConfig();
        if (cap_ > type(uint256).max / price_) revert InvalidConfig();
        adminAccount = msg.sender;
        operatorAccount = operator_;
        tokenAccount = token_;
        unitPrice = price_;
        saleCap = cap_;
    }

    function admin() external view override returns (address) { return adminAccount; }
    function operator() external view override returns (address) { return operatorAccount; }
    function token() external view override returns (address) { return tokenAccount; }
    function price() external view override returns (uint256) { return unitPrice; }
    function cap() external view override returns (uint256) { return saleCap; }
    function sold() external view override returns (uint256) { return unitsSold; }
    function isOpen() external view override returns (bool) { return saleOpen; }

    function setOperator(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (account == address(0)) revert InvalidConfig();
        operatorAccount = account;
        emit OperatorSet(account);
    }

    function setOpen(bool open) external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        saleOpen = open;
        emit SaleStateSet(open);
    }

    function buy(uint256 amount) external payable override {
        if (!saleOpen) revert SaleClosed();
        if (amount == 0) revert ZeroAmount();
        if (amount > saleCap - unitsSold) revert CapExceeded();
        uint256 cost = amount * unitPrice;
        if (msg.value != cost) revert IncorrectPayment();
        unitsSold += amount;
        if (!IERC20SaleToken(tokenAccount).transfer(msg.sender, amount)) revert TokenTransferFailed();
        emit Purchased(msg.sender, amount, cost);
    }

    function withdraw(address payable to) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (to == address(0)) revert InvalidRecipient();
        uint256 amount = address(this).balance;
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert PaymentFailed();
        emit Withdrawn(to, amount);
    }
}
