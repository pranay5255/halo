// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract OnyxInterestSharePool is IContract {
    IERC20 private immutable _asset;
    address private immutable _admin;
    address private _operator;

    uint256 private _totalAssets;
    uint256 private _totalShares;
    uint256 private _totalDebtAssets;
    uint256 private _totalDebtShares;

    mapping(address => uint256) private _shares;
    mapping(address => uint256) private _debtShares;

    constructor(IERC20 asset_) {
        if (address(asset_) == address(0)) revert ZeroAddress();
        _asset = asset_;
        _admin = msg.sender;
    }

    modifier onlyAdmin() {
        if (msg.sender != _admin) revert NotAdmin();
        _;
    }

    modifier onlyOperator() {
        if (msg.sender != _operator) revert NotOperator();
        _;
    }

    function asset() external view override returns (IERC20) {
        return _asset;
    }

    function admin() external view override returns (address) {
        return _admin;
    }

    function operator() external view override returns (address) {
        return _operator;
    }

    function totalAssets() external view override returns (uint256) {
        return _totalAssets;
    }

    function totalShares() external view override returns (uint256) {
        return _totalShares;
    }

    function totalDebtAssets() external view override returns (uint256) {
        return _totalDebtAssets;
    }

    function totalDebtShares() external view override returns (uint256) {
        return _totalDebtShares;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return _shares[account];
    }

    function debtSharesOf(address account) external view override returns (uint256) {
        return _debtShares[account];
    }

    function previewDeposit(uint256 assets) public view override returns (uint256) {
        if (_totalShares == 0 || _totalAssets == 0) return assets;
        return assets * _totalShares / _totalAssets;
    }

    function previewWithdraw(uint256 shares) public view override returns (uint256) {
        if (_totalShares == 0) return 0;
        return (shares * _totalAssets + _totalShares - 1) / _totalShares;
    }

    function previewBorrow(uint256 assets) public view override returns (uint256) {
        if (_totalDebtShares == 0 || _totalDebtAssets == 0) return assets;
        return assets * _totalDebtShares / _totalDebtAssets;
    }

    function previewRepay(uint256 debtShares) public view override returns (uint256) {
        if (_totalDebtShares == 0) return 0;
        return debtShares * _totalDebtAssets / _totalDebtShares;
    }

    function setOperator(address newOperator) external override onlyAdmin {
        if (newOperator == address(0)) revert ZeroAddress();
        address previous = _operator;
        _operator = newOperator;
        emit OperatorSet(previous, newOperator);
    }

    function accrueInterest(uint256 amount) external override onlyOperator {
        if (amount == 0) revert ZeroAmount();
        _totalAssets += amount;
        emit InterestAccrued(msg.sender, amount, _totalAssets);
    }

    function deposit(uint256 assets) external override returns (uint256 shares) {
        if (assets == 0) revert ZeroAmount();
        shares = previewDeposit(assets);
        if (!IERC20(_asset).transferFrom(msg.sender, address(this), assets)) revert TransferFailed();
        _shares[msg.sender] += shares;
        _totalShares += shares;
        _totalAssets += assets;
        emit Deposit(msg.sender, assets, shares);
    }

    function withdraw(uint256 shares) external override returns (uint256 assets) {
        if (shares == 0) revert ZeroAmount();
        if (shares > _shares[msg.sender]) revert InsufficientShares();
        assets = previewWithdraw(shares);
        if (assets == 0) revert ZeroAmount();
        if (assets > IERC20(_asset).balanceOf(address(this))) revert InsufficientLiquidity();
        _shares[msg.sender] -= shares;
        _totalShares -= shares;
        _totalAssets -= assets;
        if (!IERC20(_asset).transfer(msg.sender, assets)) revert TransferFailed();
        emit Withdraw(msg.sender, shares, assets);
    }

    function borrow(uint256 assets) external override returns (uint256 debtShares) {
        if (assets == 0) revert ZeroAmount();
        if (assets > IERC20(_asset).balanceOf(address(this))) revert InsufficientLiquidity();
        debtShares = previewBorrow(assets);
        _debtShares[msg.sender] += debtShares;
        _totalDebtShares += debtShares;
        _totalDebtAssets += assets;
        if (!IERC20(_asset).transfer(msg.sender, assets)) revert TransferFailed();
        emit Borrow(msg.sender, assets, debtShares);
    }

    function repay(uint256 debtShares) external override returns (uint256 assets) {
        if (debtShares == 0) revert ZeroAmount();
        if (debtShares > _debtShares[msg.sender]) revert InsufficientShares();
        assets = previewRepay(debtShares);
        if (assets == 0) revert ZeroAmount();
        if (!IERC20(_asset).transferFrom(msg.sender, address(this), assets)) revert TransferFailed();
        _debtShares[msg.sender] -= debtShares;
        _totalDebtShares -= debtShares;
        _totalDebtAssets -= assets;
        emit Repay(msg.sender, debtShares, assets);
    }
}
