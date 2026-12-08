// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract ThorneBatchPayRouter is IContract {
    address private adminAddr;
    address private operatorAddr;
    mapping(uint256 => uint256) private prices;
    mapping(uint256 => bool) private filledOrders;

    constructor() {
        adminAddr = msg.sender;
    }

    function admin() external view override returns (address) {
        return adminAddr;
    }

    function operator() external view override returns (address) {
        return operatorAddr;
    }

    function setOperator(address newOperator) external override {
        if (msg.sender != adminAddr) revert NotAdmin();
        if (newOperator == address(0)) revert ZeroAddress();
        address previous = operatorAddr;
        operatorAddr = newOperator;
        emit OperatorSet(previous, newOperator);
    }

    function setPrice(uint256 orderId, uint256 price) external override {
        if (msg.sender != operatorAddr) revert NotOperator();
        if (price == 0) revert ZeroPrice();
        prices[orderId] = price;
        emit OrderPriced(orderId, price);
    }

    function priceOf(uint256 orderId) external view override returns (uint256) {
        return prices[orderId];
    }

    function isFilled(uint256 orderId) external view override returns (bool) {
        return filledOrders[orderId];
    }

    function fillBatch(uint256[] calldata orderIds) external payable override {
        uint256 total;
        for (uint256 i = 0; i < orderIds.length; ++i) {
            uint256 price = prices[orderIds[i]];
            if (price == 0) revert UnpricedOrder();
            if (filledOrders[orderIds[i]]) revert AlreadyFilled();
            total += price;
        }
        if (msg.value != total) revert Underfunded();
        for (uint256 i = 0; i < orderIds.length; ++i) {
            filledOrders[orderIds[i]] = true;
            emit Filled(msg.sender, orderIds[i], prices[orderIds[i]]);
        }
    }

    function withdraw(address to, uint256 amount) external override {
        if (msg.sender != adminAddr) revert NotAdmin();
        if (amount > address(this).balance) revert InsufficientBalance();
        (bool ok, ) = to.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Withdrawn(to, amount);
    }

    function rescueToken(address token, address to, uint256 amount) external override {
        if (msg.sender != adminAddr) revert NotAdmin();
        uint256 balance = IERC20(token).balanceOf(address(this));
        if (balance < amount) revert InsufficientTokenBalance();
        if (!IERC20(token).transfer(to, amount)) revert TokenTransferFailed();
        emit TokenRescued(token, to, amount);
    }
}
