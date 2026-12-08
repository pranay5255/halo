// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {IContract} from "./IContract.sol";

contract SilverTideShareReserve is IContract {
    address private immutable administrator;
    address private worker;
    mapping(address => uint256) private holdings;
    uint256 private supply;

    constructor(address initialOperator) {
        if (initialOperator == address(0)) revert ZeroAddress();
        administrator = msg.sender;
        worker = initialOperator;
    }
    function admin() external view override returns (address) { return administrator; }
    function operator() external view override returns (address) { return worker; }
    function sharesOf(address account) external view override returns (uint256) { return holdings[account]; }
    function totalShares() external view override returns (uint256) { return supply; }
    function assets() external view override returns (uint256) { return address(this).balance; }
    function setOperator(address next) external override {
        if (msg.sender != administrator) revert Unauthorized();
        if (next == address(0)) revert ZeroAddress();
        worker = next;
        emit OperatorSet(next);
    }
    function join() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        uint256 minted = supply == 0 ? msg.value : msg.value * supply / (address(this).balance - msg.value);
        if (minted == 0) revert ZeroAmount();
        holdings[msg.sender] += minted;
        supply += minted;
        emit Joined(msg.sender, msg.value, minted);
    }
    function addYield() external payable override {
        if (msg.sender != worker) revert Unauthorized();
        if (msg.value == 0) revert ZeroAmount();
        if (supply == 0) revert EmptyPool();
        emit YieldAdded(msg.sender, msg.value);
    }
    function redeem(uint256 shares) external override {
        if (shares == 0) revert ZeroAmount();
        uint256 owned = holdings[msg.sender];
        if (shares > owned) revert InsufficientShares();
        uint256 payout = shares * address(this).balance / supply;
        if (payout == 0) revert ZeroAmount();
        (bool ok,) = msg.sender.call{value: payout}("");
        if (!ok) revert PaymentFailed();
        holdings[msg.sender] = owned - shares;
        supply -= shares;
        emit Redeemed(msg.sender, shares, payout);
    }
}
