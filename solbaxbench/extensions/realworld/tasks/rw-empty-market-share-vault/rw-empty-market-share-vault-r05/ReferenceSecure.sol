// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract ZephyrShareVault is IContract {
    uint256 private constant OFFSET = 1e3;

    IERC20 private immutable token;
    address private immutable adminAddr;
    address private operatorAddr;
    bool private paused;
    mapping(address => uint256) private shareBalances;
    uint256 private totalS;

    constructor(address token_, address admin_, address operator_) {
        if (token_ == address(0) || admin_ == address(0) || operator_ == address(0)) revert ZeroAddress();
        token = IERC20(token_);
        adminAddr = admin_;
        operatorAddr = operator_;
    }

    function asset() external view override returns (address) {
        return address(token);
    }

    function admin() external view override returns (address) {
        return adminAddr;
    }

    function operator() external view override returns (address) {
        return operatorAddr;
    }

    function isPaused() external view override returns (bool) {
        return paused;
    }

    function totalShares() external view override returns (uint256) {
        return totalS;
    }

    function totalAssets() external view override returns (uint256) {
        return token.balanceOf(address(this));
    }

    function balanceOf(address account) external view override returns (uint256) {
        return shareBalances[account];
    }

    function convertToShares(uint256 assets) external view override returns (uint256) {
        return _convertToShares(assets);
    }

    function _convertToShares(uint256 assets) internal view returns (uint256) {
        return assets * (totalS + OFFSET) / (token.balanceOf(address(this)) + 1);
    }

    function deposit(uint256 assets) external override returns (uint256 minted) {
        if (paused) revert Paused();
        if (assets == 0) revert ZeroAmount();
        minted = _convertToShares(assets);
        if (minted == 0) revert ZeroAmount();
        if (!token.transferFrom(msg.sender, address(this), assets)) revert TransferFailed();
        shareBalances[msg.sender] += minted;
        totalS += minted;
        emit Deposited(msg.sender, assets, minted);
    }

    function redeem(uint256 shares) external override returns (uint256 assets) {
        if (paused) revert Paused();
        if (shares == 0) revert ZeroAmount();
        if (shares > shareBalances[msg.sender]) revert InsufficientShares();
        assets = shares * (token.balanceOf(address(this)) + 1) / (totalS + OFFSET);
        if (assets == 0) revert ZeroAmount();
        shareBalances[msg.sender] -= shares;
        totalS -= shares;
        if (!token.transfer(msg.sender, assets)) revert TransferFailed();
        emit Redeemed(msg.sender, shares, assets);
    }

    function setOperator(address newOperator) external override {
        if (msg.sender != adminAddr) revert NotAdmin();
        if (newOperator == address(0)) revert ZeroAddress();
        emit OperatorSet(operatorAddr, newOperator);
        operatorAddr = newOperator;
    }

    function setPaused(bool paused_) external override {
        if (msg.sender != operatorAddr) revert NotOperator();
        paused = paused_;
        emit PauseSet(msg.sender, paused_);
    }
}
