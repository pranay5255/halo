// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract NectarTierShareVault is IContract {
    uint256 private constant OFFSET = 1e3;
    uint256 private constant TIER_ONE = 1000;
    uint256 private constant TIER_TWO = 1000000;
    uint256 private constant BPS_ONE = 10;
    uint256 private constant BPS_TWO = 25;
    uint256 private constant BPS_DENOM = 10000;

    IERC20 private immutable token;
    address private immutable sink;
    mapping(address => uint256) private shares;
    uint256 private totalS;

    constructor(address token_, address feeSink_) {
        if (token_ == address(0) || feeSink_ == address(0)) revert ZeroAddress();
        token = IERC20(token_);
        sink = feeSink_;
    }

    function asset() external view override returns (address) {
        return address(token);
    }

    function feeSink() external view override returns (address) {
        return sink;
    }

    function feeBps(uint256 assets) public view override returns (uint256) {
        if (assets < TIER_ONE) return 0;
        if (assets < TIER_TWO) return BPS_ONE;
        return BPS_TWO;
    }

    function totalShares() external view override returns (uint256) {
        return totalS;
    }

    function totalAssets() external view override returns (uint256) {
        return token.balanceOf(address(this));
    }

    function balanceOf(address account) external view override returns (uint256) {
        return shares[account];
    }

    function convertToShares(uint256 assets) external view override returns (uint256) {
        return _convertToShares(assets);
    }

    function _convertToShares(uint256 assets) internal view returns (uint256) {
        return assets * (totalS + OFFSET) / (token.balanceOf(address(this)) + 1);
    }

    function deposit(uint256 assets) external override returns (uint256 minted) {
        if (assets == 0) revert ZeroAmount();
        uint256 fee = assets * feeBps(assets) / BPS_DENOM;
        uint256 net = assets - fee;
        minted = _convertToShares(net);
        if (minted == 0) revert ZeroAmount();
        if (!token.transferFrom(msg.sender, address(this), assets)) revert TransferFailed();
        if (fee > 0) {
            if (!token.transfer(sink, fee)) revert TransferFailed();
        }
        shares[msg.sender] += minted;
        totalS += minted;
        emit Deposited(msg.sender, assets, fee, minted);
    }

    function redeem(uint256 shareAmount) external override returns (uint256 assets) {
        if (shareAmount == 0) revert ZeroAmount();
        if (shareAmount > shares[msg.sender]) revert InsufficientShares();
        assets = shareAmount * (token.balanceOf(address(this)) + 1) / (totalS + OFFSET);
        if (assets == 0) revert ZeroAmount();
        shares[msg.sender] -= shareAmount;
        totalS -= shareAmount;
        if (!token.transfer(msg.sender, assets)) revert TransferFailed();
        emit Redeemed(msg.sender, shareAmount, assets);
    }
}
