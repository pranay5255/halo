// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract HearthFillEscrow is IContract {
    struct Order { address seller; address token; uint256 available; uint256 price; }
    struct Request { address buyer; uint256 orderId; uint256 units; bool pending; }
    mapping(uint256 => Order) private orders;
    mapping(uint256 => Request) private requests;
    mapping(address => uint256) private credits;
    uint256 private nextOrder = 1;
    uint256 private nextRequest = 1;

    function createOrder(address token, uint256 units, uint256 price) external override returns (uint256 id) {
        if (units == 0 || price == 0) revert InvalidAmount();
        if (token.code.length == 0) revert InvalidToken();
        id = nextOrder++;
        orders[id] = Order(msg.sender, token, units, price);
        if (!IERC20(token).transferFrom(msg.sender, address(this), units)) revert TransferFailed();
        emit OrderCreated(id, msg.sender, token, units, price);
    }

    function requestFill(uint256 orderId, uint256 units) external payable override returns (uint256 id) {
        Order storage o = orders[orderId];
        if (o.seller == address(0)) revert InvalidOrder();
        if (units == 0) revert InvalidAmount();
        if (units > o.available) revert InsufficientUnits();
        if (msg.value != units * o.price) revert IncorrectPayment();
        o.available -= units;
        id = nextRequest++;
        requests[id] = Request(msg.sender, orderId, units, true);
        emit FillRequested(id, orderId, msg.sender, units);
    }

    function executeFill(uint256 requestId) external override {
        Request storage r = requests[requestId];
        if (!r.pending) revert InvalidRequest();
        r.pending = false;
        Order storage o = orders[r.orderId];
        credits[o.seller] += r.units * o.price;
        if (!IERC20(o.token).transfer(r.buyer, r.units)) revert TransferFailed();
        emit FillExecuted(requestId);
    }

    function cancelFill(uint256 requestId) external override {
        Request storage r = requests[requestId];
        if (!r.pending) revert InvalidRequest();
        if (msg.sender != r.buyer) revert NotBuyer();
        r.pending = false;
        Order storage o = orders[r.orderId];
        o.available += r.units;
        credits[r.buyer] += r.units * o.price;
        emit FillCancelled(requestId);
    }

    function withdrawCredit(uint256 amount) external override {
        if (amount == 0) revert InvalidAmount();
        if (amount > credits[msg.sender]) revert InsufficientCredit();
        credits[msg.sender] -= amount;
        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit CreditWithdrawn(msg.sender, amount);
    }

    function order(uint256 id) external view override returns (address seller, address token, uint256 available, uint256 price) {
        Order storage o = orders[id];
        return (o.seller, o.token, o.available, o.price);
    }

    function request(uint256 id) external view override returns (address buyer, uint256 orderId, uint256 units, bool pending) {
        Request storage r = requests[id];
        return (r.buyer, r.orderId, r.units, r.pending);
    }

    function creditOf(address account) external view override returns (uint256) { return credits[account]; }
}
