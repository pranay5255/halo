// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20Token, IPriceFeed} from "./IContract.sol";

contract FjordTwinAssetShares is IContract {
    IERC20Token private immutable a;
    IERC20Token private immutable b;
    IPriceFeed private immutable feed;
    mapping(address => uint256) private holdings;
    uint256 private supply;
    bool private entered;

    constructor(address assetA, address assetB, address priceFeed) {
        if (assetA == address(0) || assetB == address(0) || priceFeed == address(0) || assetA == assetB) revert InvalidAddress();
        a = IERC20Token(assetA);
        b = IERC20Token(assetB);
        feed = IPriceFeed(priceFeed);
    }

    function _enter() private {
        if (entered) revert Busy();
        entered = true;
    }

    function _price() private view returns (uint256 p) {
        p = feed.price();
        if (p == 0) revert InvalidPrice();
    }

    function _value(uint256 p) private view returns (uint256) {
        return a.balanceOf(address(this)) + b.balanceOf(address(this)) * p / 1e18;
    }

    function _checkAsset(address asset) private view {
        if (asset != address(a) && asset != address(b)) revert UnsupportedAsset();
    }

    function join(address asset, uint256 amount) external override {
        _enter();
        _checkAsset(asset);
        if (amount == 0) revert ZeroAmount();
        uint256 p = _price();
        uint256 value = asset == address(a) ? amount : amount * p / 1e18;
        if (value == 0) revert ZeroValue();
        uint256 minted = value;
        if (supply != 0) {
            uint256 prior = _value(p);
            if (prior == 0) revert ZeroValue();
            minted = value * supply / prior;
            if (minted == 0) revert ZeroValue();
        }
        if (!IERC20Token(asset).transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        holdings[msg.sender] += minted;
        supply += minted;
        emit Joined(msg.sender, asset, amount, minted);
        entered = false;
    }

    function exit(address asset, uint256 shares) external override {
        _checkAsset(asset);
        if (shares == 0) revert ZeroAmount();
        uint256 held = holdings[msg.sender];
        if (shares > held) revert InsufficientShares();
        uint256 oldSupply = supply;
        uint256 p = _price();
        uint256 value = shares * _value(p) / oldSupply;
        uint256 amount = asset == address(a) ? value : value * 1e18 / p;
        if (amount == 0) revert ZeroValue();
        if (amount > IERC20Token(asset).balanceOf(address(this))) revert InsufficientLiquidity();
        if (!IERC20Token(asset).transfer(msg.sender, amount)) revert TransferFailed();
        holdings[msg.sender] = held - shares;
        supply = oldSupply - shares;
        emit Exited(msg.sender, asset, amount, shares);
    }

    function sharesOf(address account) external view override returns (uint256) { return holdings[account]; }
    function totalShares() external view override returns (uint256) { return supply; }
    function totalValue() external view override returns (uint256) { return _value(_price()); }
}
