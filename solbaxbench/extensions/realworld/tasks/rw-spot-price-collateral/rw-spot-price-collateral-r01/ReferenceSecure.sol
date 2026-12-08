// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPoolPriceFeed} from "./IContract.sol";

contract WexfordSpotDesk is IContract {
    uint256 private constant MAX_AGE = 1 hours;
    uint256 private constant MAX_DEVIATION_BPS = 500;
    uint256 private constant LTV_BPS = 8000;

    struct Request {
        address borrower;
        uint256 amount;
        uint256 price;
        uint256 reserveCollateral;
        uint256 reserveLoan;
        bool executed;
    }

    IERC20 private immutable collateralToken_;
    IERC20 private immutable loanToken_;
    IPoolPriceFeed private immutable pool_;
    mapping(address => uint256) private collateral;
    mapping(address => uint256) private debt;
    mapping(uint256 => Request) private requests;
    uint256 private nextRequestId;

    constructor(address collateralToken__, address loanToken__, address pool__) {
        collateralToken_ = IERC20(collateralToken__);
        loanToken_ = IERC20(loanToken__);
        pool_ = IPoolPriceFeed(pool__);
    }

    function collateralToken() external view override returns (address) {
        return address(collateralToken_);
    }

    function loanToken() external view override returns (address) {
        return address(loanToken_);
    }

    function pool() external view override returns (address) {
        return address(pool_);
    }

    function maxPriceAge() external view override returns (uint256) {
        return MAX_AGE;
    }

    function maxReserveDeviationBps() external view override returns (uint256) {
        return MAX_DEVIATION_BPS;
    }

    function collateralOf(address account) external view override returns (uint256) {
        return collateral[account];
    }

    function debtOf(address account) external view override returns (uint256) {
        return debt[account];
    }

    function requestCount() external view override returns (uint256) {
        return nextRequestId;
    }

    function requestBorrower(uint256 requestId) external view override returns (address) {
        return requests[requestId].borrower;
    }

    function requestAmount(uint256 requestId) external view override returns (uint256) {
        return requests[requestId].amount;
    }

    function requestPrice(uint256 requestId) external view override returns (uint256) {
        return requests[requestId].price;
    }

    function requestExecuted(uint256 requestId) external view override returns (bool) {
        return requests[requestId].executed;
    }

    function _quote() private view returns (uint256) {
        (uint256 price, uint256 updatedAt) = pool_.latestPrice();
        if (price == 0) revert InvalidPrice();
        if (updatedAt == 0 || updatedAt > block.timestamp || block.timestamp - updatedAt > MAX_AGE) {
            revert StalePrice();
        }
        return price;
    }

    function _maxDebt(address account, uint256 price) private view returns (uint256) {
        return collateral[account] * price / 1e18 * LTV_BPS / 10000;
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!collateralToken_.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        collateral[msg.sender] += amount;
        emit Deposited(msg.sender, amount);
    }

    function requestBorrow(uint256 amount) external override returns (uint256 requestId) {
        if (amount == 0) revert ZeroAmount();
        uint256 price = _quote();
        (uint256 reserveCollateral, uint256 reserveLoan) = pool_.getReserves();
        requestId = nextRequestId;
        nextRequestId += 1;
        requests[requestId] = Request({
            borrower: msg.sender,
            amount: amount,
            price: price,
            reserveCollateral: reserveCollateral,
            reserveLoan: reserveLoan,
            executed: false
        });
        emit BorrowRequested(requestId, msg.sender, amount, price);
    }

    function executeBorrow(uint256 requestId) external override {
        Request storage request = requests[requestId];
        if (request.borrower == address(0)) revert NoSuchRequest();
        if (request.executed) revert RequestAlreadyExecuted();
        if (request.borrower != msg.sender) revert NotRequestOwner();
        (uint256 reserveCollateral, uint256 reserveLoan) = pool_.getReserves();
        if (reserveCollateral == 0) revert InvalidPrice();
        uint256 collateralDiff = reserveCollateral > request.reserveCollateral
            ? reserveCollateral - request.reserveCollateral
            : request.reserveCollateral - reserveCollateral;
        uint256 loanDiff = reserveLoan > request.reserveLoan
            ? reserveLoan - request.reserveLoan
            : request.reserveLoan - reserveLoan;
        if (collateralDiff * 10000 > request.reserveCollateral * MAX_DEVIATION_BPS) revert PoolSkewed();
        if (loanDiff * 10000 > request.reserveLoan * MAX_DEVIATION_BPS) revert PoolSkewed();
        if (debt[msg.sender] + request.amount > _maxDebt(msg.sender, request.price)) revert InsufficientCollateral();
        request.executed = true;
        debt[msg.sender] += request.amount;
        if (!loanToken_.transfer(msg.sender, request.amount)) revert TransferFailed();
        emit BorrowExecuted(requestId, msg.sender, request.amount);
    }

    function cancelRequest(uint256 requestId) external override {
        Request storage request = requests[requestId];
        if (request.borrower == address(0)) revert NoSuchRequest();
        if (request.executed) revert RequestAlreadyExecuted();
        if (request.borrower != msg.sender) revert NotRequestOwner();
        delete requests[requestId];
        emit RequestCancelled(requestId);
    }

    function repay(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > debt[msg.sender]) revert ExcessiveRepayment();
        if (!loanToken_.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        debt[msg.sender] -= amount;
        emit Repaid(msg.sender, amount);
    }

    function withdrawCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 held = collateral[msg.sender];
        if (amount > held) revert InsufficientCollateral();
        uint256 remaining = held - amount;
        if (debt[msg.sender] > 0) {
            uint256 price = _quote();
            if (debt[msg.sender] > _maxDebt(msg.sender, price) - (held - remaining) * price / 1e18 * LTV_BPS / 10000 + (held - remaining) * price / 1e18 * LTV_BPS / 10000) revert InsufficientCollateral();
            if (debt[msg.sender] > remaining * price / 1e18 * LTV_BPS / 10000) revert InsufficientCollateral();
        }
        collateral[msg.sender] = remaining;
        if (!collateralToken_.transfer(msg.sender, amount)) revert TransferFailed();
        emit CollateralWithdrawn(msg.sender, amount);
    }
}
