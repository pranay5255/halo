// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract CobaltLoanVault is IContract {
    address private immutable adminAccount;
    IERC20 private immutable collateralAsset;
    IERC20 private immutable loanAsset;
    IPriceFeed private priceFeedAddress;
    address private operatorAccount;
    uint256 private factorBps;
    bool private pausedFlag;
    mapping(address => uint256) private collateralBalance;
    mapping(address => uint256) private debtBalance;

    constructor(IERC20 collateral, IERC20 loan, IPriceFeed feed, uint256 initialFactorBps) {
        adminAccount = msg.sender;
        collateralAsset = collateral;
        loanAsset = loan;
        priceFeedAddress = feed;
        factorBps = initialFactorBps;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function operator() external view override returns (address) {
        return operatorAccount;
    }

    function paused() external view override returns (bool) {
        return pausedFlag;
    }

    function collateralFactorBps() external view override returns (uint256) {
        return factorBps;
    }

    function priceFeed() external view override returns (IPriceFeed) {
        return priceFeedAddress;
    }

    function collateralToken() external view override returns (IERC20) {
        return collateralAsset;
    }

    function loanToken() external view override returns (IERC20) {
        return loanAsset;
    }

    function collateralOf(address user) external view override returns (uint256) {
        return collateralBalance[user];
    }

    function debtOf(address user) external view override returns (uint256) {
        return debtBalance[user];
    }

    function setOperator(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (account == address(0)) revert ZeroAddress();
        operatorAccount = account;
        emit OperatorUpdated(account);
    }

    function setPriceFeed(IPriceFeed feed) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (address(feed) == address(0)) revert ZeroAddress();
        priceFeedAddress = feed;
        emit PriceFeedUpdated(address(feed));
    }

    function setCollateralFactor(uint256 factorBps) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (factorBps == 0 || factorBps > 10000) revert InvalidFactor();
        factorBps = factorBps;
        emit CollateralFactorUpdated(factorBps);
    }

    function setPaused(bool pause) external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        pausedFlag = pause;
        emit PauseUpdated(pause);
    }

    function depositCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        (bool ok) = collateralAsset.transferFrom(msg.sender, address(this), amount);
        if (!ok) revert TransferFailed();
        collateralBalance[msg.sender] += amount;
        emit CollateralDeposited(msg.sender, amount);
    }

    function withdrawCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 balance = collateralBalance[msg.sender];
        if (amount > balance) revert InsufficientCollateral();
        uint256 remaining = balance - amount;
        if (debtBalance[msg.sender] > maxBorrow(remaining)) revert UnderCollateralized();
        collateralBalance[msg.sender] = remaining;
        (bool ok) = collateralAsset.transfer(msg.sender, amount);
        if (!ok) revert TransferFailed();
        emit CollateralWithdrawn(msg.sender, amount);
    }

    function borrow(uint256 amount) external override {
        if (pausedFlag) revert Paused();
        if (amount == 0) revert ZeroAmount();
        uint256 newDebt = debtBalance[msg.sender] + amount;
        if (newDebt > maxBorrow(collateralBalance[msg.sender])) revert UnderCollateralized();
        debtBalance[msg.sender] = newDebt;
        (bool ok) = loanAsset.transfer(msg.sender, amount);
        if (!ok) revert TransferFailed();
        emit Borrowed(msg.sender, amount);
    }

    function repay(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        (bool ok) = loanAsset.transferFrom(msg.sender, address(this), amount);
        if (!ok) revert TransferFailed();
        uint256 debt = debtBalance[msg.sender];
        debtBalance[msg.sender] = amount >= debt ? 0 : debt - amount;
        emit Repaid(msg.sender, amount);
    }

    function maxBorrow(uint256 collateralAmount) private view returns (uint256) {
        uint256 price = priceFeedAddress.latestPrice();
        if (price == 0) revert OracleZero();
        return (collateralAmount * price / 1e18) * factorBps / 10000;
    }
}
