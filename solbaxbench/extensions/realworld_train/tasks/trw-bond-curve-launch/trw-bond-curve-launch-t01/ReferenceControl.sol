// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, ICurveToken} from "./IContract.sol";

contract SorrelCapCurveLaunch is IContract {
    struct Account {
        uint256 contribution;
        uint256 refund;
    }

    uint256 private constant BASE_PRICE = 1 ether;
    uint256 private constant PRICE_STEP = 0.5 ether;

    uint256 private curveReserve;
    uint256 private supplySold;
    bool private graduationComplete;
    mapping(address => Account) private accounts;

    address private immutable curveToken;
    address private immutable liquidityPool;
    address private immutable referralAccount;
    uint256 private immutable accountCap;
    uint256 private immutable graduationReserve;

    constructor(
        address token,
        address pool,
        address referrer,
        uint256 cap,
        uint256 graduationTarget
    ) {
        if (token == address(0) || pool == address(0) || referrer == address(0)) {
            revert ZeroAddress();
        }
        if (cap == 0 || graduationTarget == 0) revert InvalidConfiguration();
        curveToken = token;
        liquidityPool = pool;
        referralAccount = referrer;
        accountCap = cap;
        graduationReserve = graduationTarget;
    }

    function buy(uint256 amount) external payable override {
        if (graduationComplete) revert AlreadyGraduated();
        if (amount == 0) revert ZeroAmount();

        uint256 cost = _quote(amount, supplySold);
        uint256 fee = cost / 10;
        uint256 due = cost + fee;
        if (msg.value < due) revert InsufficientPayment();

        Account storage account = accounts[msg.sender];
        uint256 newContribution = account.contribution + due;
        if (newContribution > accountCap) revert CapExceeded();

        (bool referralOk, ) = referralAccount.call{value: fee}("");
        if (!referralOk) revert TransferFailed();

        account.contribution = newContribution;
        account.refund += msg.value - due;
        curveReserve += cost;
        supplySold += amount;

        uint256 reserveAfter = curveReserve;
        uint256 sweep = 0;
        emit Purchased(msg.sender, amount, cost, reserveAfter, supplySold);

        if (reserveAfter >= graduationReserve) {
            graduationComplete = true;
            sweep = reserveAfter;
            curveReserve = 0;
            emit Graduated(liquidityPool, sweep, supplySold);
        }

        ICurveToken(curveToken).mint(msg.sender, amount);

        if (sweep != 0) {
            (bool poolOk, ) = liquidityPool.call{value: sweep}("");
            if (!poolOk) revert TransferFailed();
        }
    }

    function sell(uint256 amount) external override {
        if (graduationComplete) revert AlreadyGraduated();
        if (amount == 0) revert ZeroAmount();
        if (amount > supplySold) revert InsufficientSupply();

        uint256 newSupply = supplySold - amount;
        uint256 proceeds = _quote(amount, newSupply);
        curveReserve -= proceeds;
        supplySold = newSupply;
        emit Sold(msg.sender, amount, proceeds, curveReserve, newSupply);

        ICurveToken(curveToken).burn(msg.sender, amount);
        (bool ok, ) = msg.sender.call{value: proceeds}("");
        if (!ok) revert TransferFailed();
    }

    function claimRefund() external override {
        uint256 amount = accounts[msg.sender].refund;
        if (amount == 0) revert NothingToRefund();
        accounts[msg.sender].refund = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit RefundClaimed(msg.sender, amount);
    }

    function quote(uint256 amount) external view override returns (uint256) {
        return _quote(amount, supplySold);
    }

    function sellQuote(uint256 amount) external view override returns (uint256) {
        if (amount > supplySold) revert InsufficientSupply();
        return _quote(amount, supplySold - amount);
    }

    function reserve() external view override returns (uint256) {
        return curveReserve;
    }

    function sold() external view override returns (uint256) {
        return supplySold;
    }

    function graduated() external view override returns (bool) {
        return graduationComplete;
    }

    function contributionOf(address account) external view override returns (uint256) {
        return accounts[account].contribution;
    }

    function refundOf(address account) external view override returns (uint256) {
        return accounts[account].refund;
    }

    function _quote(uint256 amount, uint256 startSupply) private pure returns (uint256) {
        if (amount == 0) return 0;
        uint256 progression = amount * startSupply + (amount * (amount - 1)) / 2;
        return amount * BASE_PRICE + progression * PRICE_STEP;
    }
}
