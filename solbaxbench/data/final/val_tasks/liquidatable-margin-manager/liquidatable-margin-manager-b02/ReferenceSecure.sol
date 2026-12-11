// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract KestrelMarginDesk is IContract {
    struct Position { uint256 collateral; uint256 debt; }
    struct Request { address requester; uint256 time; uint256 price; }
    IERC20 private immutable asset;
    IPriceFeed private immutable oracle;
    mapping(address => Position) private positions;
    mapping(address => Request) private requests;

    constructor(address token_, address feed_) { asset = IERC20(token_); oracle = IPriceFeed(feed_); }
    function token() external view override returns (address) { return address(asset); }
    function feed() external view override returns (address) { return address(oracle); }
    function position(address account) external view override returns (uint256 collateral, uint256 debt) {
        Position storage p = positions[account]; return (p.collateral, p.debt);
    }
    function pending(address account) external view override returns (address requester, uint256 time, uint256 price) {
        Request storage r = requests[account]; return (r.requester, r.time, r.price);
    }
    function priceNow() private view returns (uint256) {
        (int256 price, uint256 updatedAt) = oracle.latestPrice();
        if (price <= 0) revert InvalidPrice();
        if (updatedAt == 0 || updatedAt > block.timestamp || block.timestamp - updatedAt > 1 hours) revert StalePrice();
        return uint256(price);
    }
    function limit(uint256 collateral, uint256 price) private pure returns (uint256) {
        return (collateral * price / 1e18) * 80 / 100;
    }
    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!asset.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        positions[msg.sender].collateral += amount;
        emit Deposited(msg.sender, amount);
    }
    function borrow(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Position storage p = positions[msg.sender];
        if (p.debt + amount > limit(p.collateral, priceNow())) revert InsufficientMargin();
        p.debt += amount;
        if (!asset.transfer(msg.sender, amount)) revert TransferFailed();
        emit Borrowed(msg.sender, amount);
    }
    function repay(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Position storage p = positions[msg.sender];
        if (amount > p.debt) revert ExcessRepayment();
        p.debt -= amount;
        if (!asset.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        emit Repaid(msg.sender, amount);
    }
    function requestSettlement(address account) external override {
        if (requests[account].requester != address(0)) revert PendingRequest();
        uint256 price = priceNow();
        Position storage p = positions[account];
        if (p.debt <= limit(p.collateral, price)) revert HealthyPosition();
        requests[account] = Request(msg.sender, block.timestamp, price);
        emit SettlementRequested(account, msg.sender, block.timestamp, price);
    }
    function executeSettlement(address account) external override {
        Request memory r = requests[account];
        if (r.requester == address(0)) revert MissingRequest();
        if (r.requester != msg.sender) revert NotRequester();
        if (block.timestamp < r.time + 60 seconds) revert TooEarly();
        Position memory p = positions[account];
        if (p.debt <= limit(p.collateral, priceNow())) revert HealthyPosition();
        delete positions[account];
        delete requests[account];
        if (!asset.transferFrom(msg.sender, address(this), p.debt)) revert TransferFailed();
        if (!asset.transfer(msg.sender, p.collateral)) revert TransferFailed();
        emit Settled(account, msg.sender, p.debt, p.collateral);
    }
    function cancelSettlement(address account) external override {
        Request memory r = requests[account];
        if (r.requester == address(0)) revert MissingRequest();
        if (r.requester != msg.sender) revert NotRequester();
        delete requests[account];
        emit SettlementCancelled(account, msg.sender);
    }
}
