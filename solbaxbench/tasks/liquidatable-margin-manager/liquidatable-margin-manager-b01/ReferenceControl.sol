// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {IContract} from "./IContract.sol";
contract QuillstoneMarginSettlement is IContract {
    uint256 private constant SCALE = 1e18;
    uint256 private constant MAX_POSITION = 1e30;
    struct Position { uint256 collateral; uint256 debt; }
    struct Request { address requester; uint256 repayment; uint256 collateralAmount; }
    mapping(address => Position) private positions;
    mapping(address => Request) private requests;
    mapping(address => uint256) private credits;
    uint256 private available;
    uint256 private currentPrice;
    address private immutable owner;
    constructor(uint256 initialPrice) {
        if (initialPrice == 0 || initialPrice > SCALE) revert BadPrice();
        owner = msg.sender;
        currentPrice = initialPrice;
    }
    function setPrice(uint256 value) external override {
        if (msg.sender != owner) revert NotOperator();
        if (value == 0 || value > SCALE) revert BadPrice();
        currentPrice = value;
        emit PriceSet(value);
    }
    function fund() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        available += msg.value;
        emit Funded(msg.sender, msg.value);
    }
    function open() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        if (requests[msg.sender].requester != address(0)) revert Pending();
        Position storage p = positions[msg.sender];
        if (msg.value > MAX_POSITION - p.collateral) revert Limit();
        p.collateral += msg.value;
        emit CollateralAdded(msg.sender, msg.value);
    }
    function borrow(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (requests[msg.sender].requester != address(0)) revert Pending();
        Position storage p = positions[msg.sender];
        if (amount > MAX_POSITION - p.debt) revert Limit();
        if (amount > available) revert Liquidity();
        uint256 nextDebt = p.debt + amount;
        if (nextDebt * SCALE > p.collateral * currentPrice) revert Unhealthy();
        p.debt = nextDebt;
        available -= amount;
        credits[msg.sender] += amount;
        emit Borrowed(msg.sender, amount);
    }
    function request(address account) external payable override {
        if (msg.value == 0) revert ZeroAmount();
        if (requests[account].requester != address(0)) revert Pending();
        Position storage p = positions[account];
        if (p.collateral * currentPrice >= p.debt * SCALE) revert Healthy();
        if (msg.value > p.debt) revert BadAmount();
        uint256 numerator = msg.value * SCALE;
        uint256 denominator = currentPrice;
        uint256 collateralAmount = numerator / denominator;
        if (numerator % denominator != 0) collateralAmount += 1;
        if (collateralAmount == 0 || collateralAmount > p.collateral) revert BadAmount();
        requests[account] = Request(msg.sender, msg.value, collateralAmount);
        emit Requested(account, msg.sender, msg.value, collateralAmount);
    }
    function execute(address account) external override {
        Request memory r = requests[account];
        if (r.requester == address(0)) revert NoRequest();
        delete requests[account];
        Position storage p = positions[account];
        p.debt -= r.repayment;
        p.collateral -= r.collateralAmount;
        available += r.repayment;
        credits[r.requester] += r.collateralAmount;
        emit Executed(account, r.requester, r.repayment, r.collateralAmount);
    }
    function claim() external override {
        uint256 amount = credits[msg.sender];
        if (amount == 0) revert ZeroAmount();
        credits[msg.sender] = 0;
        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Claimed(msg.sender, amount);
    }
    function position(address account) external view override returns (uint256 collateral, uint256 debt) {
        Position storage p = positions[account];
        return (p.collateral, p.debt);
    }
    function pendingRequest(address account) external view override returns (address requester, uint256 repayment, uint256 collateralAmount) {
        Request storage r = requests[account];
        return (r.requester, r.repayment, r.collateralAmount);
    }
    function claimable(address account) external view override returns (uint256) { return credits[account]; }
    function liquidity() external view override returns (uint256) { return available; }
    function price() external view override returns (uint256) { return currentPrice; }
    function operator() external view override returns (address) { return owner; }
}
