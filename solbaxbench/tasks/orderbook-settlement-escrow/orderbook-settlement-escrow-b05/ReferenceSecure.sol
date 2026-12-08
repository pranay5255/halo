// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract RillOrderEscrow is IContract {
    struct Order { address maker; address beneficiary; uint256 remaining; }
    IERC20 private immutable asset;
    address private immutable administrator;
    address private currentOperator;
    uint256 private nextId = 1;
    mapping(address => uint256) private credits;
    mapping(uint256 => Order) private orders;

    constructor(address token_, address operator_) {
        if (token_ == address(0) || operator_ == address(0)) revert ZeroAddress();
        asset = IERC20(token_);
        administrator = msg.sender;
        currentOperator = operator_;
    }

    function token() external view override returns (address) { return address(asset); }
    function admin() external view override returns (address) { return administrator; }
    function operator() external view override returns (address) { return currentOperator; }
    function balance(address account) external view override returns (uint256) { return credits[account]; }
    function order(uint256 id) external view override returns (address maker, address beneficiary, uint256 remaining) {
        Order storage o = orders[id];
        return (o.maker, o.beneficiary, o.remaining);
    }
    function setOperator(address next) external override {
        if (msg.sender != administrator) revert Unauthorized();
        if (next == address(0)) revert ZeroAddress();
        currentOperator = next;
        emit OperatorSet(next);
    }
    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 beforeBalance = asset.balanceOf(address(this));
        if (!asset.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        uint256 received = asset.balanceOf(address(this)) - beforeBalance;
        if (received == 0) revert ZeroAmount();
        credits[msg.sender] += received;
        emit Deposited(msg.sender, amount, received);
    }
    function openOrder(address beneficiary, uint256 amount) external override returns (uint256 id) {
        if (beneficiary == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (credits[msg.sender] < amount) revert InsufficientBalance();
        credits[msg.sender] -= amount;
        id = nextId++;
        orders[id] = Order(msg.sender, beneficiary, amount);
        emit OrderOpened(id, msg.sender, beneficiary, amount);
    }
    function fill(uint256 id, uint256 amount) external override {
        if (msg.sender != currentOperator) revert Unauthorized();
        Order storage o = orders[id];
        if (o.remaining == 0) revert InvalidOrder();
        if (amount == 0) revert ZeroAmount();
        if (amount > o.remaining) revert ExcessFill();
        o.remaining -= amount;
        credits[o.beneficiary] += amount;
        emit Filled(id, o.beneficiary, amount);
    }
    function cancel(uint256 id) external override {
        Order storage o = orders[id];
        if (o.remaining == 0) revert InvalidOrder();
        if (msg.sender != o.maker) revert Unauthorized();
        uint256 amount = o.remaining;
        o.remaining = 0;
        credits[o.maker] += amount;
        emit Cancelled(id, o.maker, amount);
    }
    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (credits[msg.sender] < amount) revert InsufficientBalance();
        credits[msg.sender] -= amount;
        if (!asset.transfer(msg.sender, amount)) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }
}
