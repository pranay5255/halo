// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract LarkspurCrowdSale is IContract {
    address private immutable adminAccount;
    IERC20 private immutable saleTokenContract;
    uint256 private immutable tokenPrice;
    uint256 private immutable totalSaleCap;
    uint256 private accountCap;
    uint256 private raised;

    mapping(address => uint256) private accountContributions;

    constructor(IERC20 token, uint256 price, uint256 accountCap_, uint256 saleCap_) {
        if (address(token) == address(0)) revert ZeroAddress();
        if (price == 0) revert InvalidPrice();
        if (accountCap_ == 0 || saleCap_ == 0) revert ZeroAmount();
        adminAccount = msg.sender;
        saleTokenContract = token;
        tokenPrice = price;
        accountCap = accountCap_;
        totalSaleCap = saleCap_;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function saleToken() external view override returns (address) {
        return address(saleTokenContract);
    }

    function pricePerToken() external view override returns (uint256) {
        return tokenPrice;
    }

    function perAccountCap() external view override returns (uint256) {
        return accountCap;
    }

    function saleCap() external view override returns (uint256) {
        return totalSaleCap;
    }

    function totalRaised() external view override returns (uint256) {
        return raised;
    }

    function contributions(address account) external view override returns (uint256) {
        return accountContributions[account];
    }

    function setPerAccountCap(uint256 newCap) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (newCap == 0) revert ZeroAmount();
        accountCap = newCap;
        emit PerAccountCapUpdated(newCap);
    }

    function contribute() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        uint256 newContribution = accountContributions[msg.sender] + msg.value;
        if (newContribution > accountCap) revert AccountCapExceeded();
        if (raised + msg.value > totalSaleCap) revert SaleCapExceeded();

        uint256 tokensBought = (msg.value * 1e18) / tokenPrice;
        if (tokensBought == 0) revert ZeroAmount();

        accountContributions[msg.sender] = newContribution;
        raised += msg.value;

        if (!saleTokenContract.transfer(msg.sender, tokensBought)) revert TransferFailed();

        emit Contributed(msg.sender, msg.value, tokensBought, newContribution);
    }

    function withdrawProceeds(address payable to, uint256 amount) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (amount > address(this).balance) revert InsufficientProceeds();
        (bool ok, ) = to.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit ProceedsWithdrawn(to, amount);
    }
}
