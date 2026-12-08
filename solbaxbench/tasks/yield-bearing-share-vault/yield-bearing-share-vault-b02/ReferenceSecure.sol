// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract WillowbrookExitFund is IContract {
    IERC20 private immutable assetToken;
    mapping(address => uint256) private shares;
    mapping(address => uint256) private requests;
    uint256 private supply;

    constructor(address token_) {
        if (token_ == address(0)) revert ZeroAddress();
        assetToken = IERC20(token_);
    }

    function token() external view override returns (address) { return address(assetToken); }
    function sharesOf(address account) external view override returns (uint256) { return shares[account]; }
    function totalShares() external view override returns (uint256) { return supply; }
    function pendingAssets(address account) external view override returns (uint256) { return requests[account]; }

    function contribute(uint256 assets) external override {
        if (assets == 0) revert ZeroAmount();
        uint256 balance = assetToken.balanceOf(address(this));
        uint256 issued;
        if (supply == 0) {
            if (balance != 0) revert InvalidPool();
            issued = assets;
        } else {
            if (balance == 0) revert InvalidPool();
            issued = assets * supply / balance;
            if (issued == 0) revert ZeroShares();
        }
        shares[msg.sender] += issued;
        supply += issued;
        if (!assetToken.transferFrom(msg.sender, address(this), assets)) revert TransferFailed();
        emit Contributed(msg.sender, assets, issued);
    }

    function requestAssets(uint256 assets) external override {
        if (assets == 0) revert ZeroAmount();
        if (requests[msg.sender] != 0) revert ExistingRequest();
        if (shares[msg.sender] == 0) revert InsufficientShares();
        requests[msg.sender] = assets;
        emit AssetsRequested(msg.sender, assets);
    }

    function cancelRequest() external override {
        uint256 assets = requests[msg.sender];
        if (assets == 0) revert NoRequest();
        delete requests[msg.sender];
        emit RequestCancelled(msg.sender, assets);
    }

    function executeRequest() external override {
        uint256 assets = requests[msg.sender];
        if (assets == 0) revert NoRequest();
        uint256 balance = assetToken.balanceOf(address(this));
        if (assets > balance) revert InsufficientAssets();
        uint256 product = assets * supply;
        uint256 burned = product / balance;
        if (product % balance != 0) burned += 1;
        if (burned > shares[msg.sender]) revert InsufficientShares();
        delete requests[msg.sender];
        shares[msg.sender] -= burned;
        supply -= burned;
        if (!assetToken.transfer(msg.sender, assets)) revert TransferFailed();
        emit RequestExecuted(msg.sender, assets, burned);
    }
}
