// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract BasaltSharePool is IContract {
    address private immutable poolToken;
    mapping(address => uint256) private shareBalance;
    mapping(address => uint256) private withdrawnVolume;
    uint256 private ethReserve;
    uint256 private tokenReserve;
    uint256 private shareSupply;

    constructor(address token_) {
        poolToken = token_;
    }

    function deposit(uint256 tokenAmount) external payable override {
        if (msg.value == 0 || tokenAmount == 0) revert ZeroAmount();
        if (!IERC20(poolToken).transferFrom(msg.sender, address(this), tokenAmount)) revert TokenTransferFailed();
        uint256 minted = msg.value + tokenAmount;
        shareBalance[msg.sender] += minted;
        shareSupply += minted;
        ethReserve += msg.value;
        tokenReserve += tokenAmount;
        emit Deposited(msg.sender, minted, msg.value, tokenAmount);
    }

    function withdraw(uint256 shares) external override {
        if (shares == 0) revert ZeroShares();
        uint256 balance = shareBalance[msg.sender];
        if (shares > balance) revert InsufficientShares();
        uint256 ethOut = ethReserve * shares / shareSupply;
        uint256 tokenOut = tokenReserve * shares / shareSupply;
        uint256 fee = ethOut * feeBps(withdrawnVolume[msg.sender]) / 10000;
        uint256 payout = ethOut - fee;
        shareBalance[msg.sender] = balance - shares;
        shareSupply -= shares;
        ethReserve -= payout;
        tokenReserve -= tokenOut;
        withdrawnVolume[msg.sender] += ethOut;
        (bool ok, ) = msg.sender.call{value: payout}("");
        if (!ok) revert TransferFailed();
        if (!IERC20(poolToken).transfer(msg.sender, tokenOut)) revert TokenTransferFailed();
        emit Withdrawn(msg.sender, shares, payout, fee, tokenOut);
    }

    function sharePrice() external view override returns (uint256) {
        if (shareSupply == 0) return 0;
        return (ethReserve + tokenReserve) * 1e18 / shareSupply;
    }

    function tierOf(address account) external view override returns (uint8) {
        uint256 v = withdrawnVolume[account];
        if (v < 5 ether) return 0;
        if (v < 50 ether) return 1;
        return 2;
    }

    function volumeOf(address account) external view override returns (uint256) {
        return withdrawnVolume[account];
    }

    function reserveEth() external view override returns (uint256) {
        return ethReserve;
    }

    function reserveToken() external view override returns (uint256) {
        return tokenReserve;
    }

    function totalShares() external view override returns (uint256) {
        return shareSupply;
    }

    function sharesOf(address account) external view override returns (uint256) {
        return shareBalance[account];
    }

    function token() external view override returns (address) {
        return poolToken;
    }

    function feeBps(uint256 volume) private pure returns (uint256) {
        if (volume < 5 ether) return 200;
        if (volume < 50 ether) return 100;
        return 50;
    }
}
