// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract NimbusOutcomeVault is IContract {
    address private immutable adminAccount;
    IERC20 private immutable token;
    address private operatorAccount;
    bool private isSettled;
    bool private winning;
    uint256 private total;
    mapping(address => uint256) private yes;
    mapping(address => uint256) private no;

    constructor(address tokenAddress) {
        if (tokenAddress == address(0)) revert ZeroAddress();
        adminAccount = msg.sender;
        token = IERC20(tokenAddress);
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function operator() external view override returns (address) {
        return operatorAccount;
    }

    function collateralToken() external view override returns (IERC20) {
        return token;
    }

    function settled() external view override returns (bool) {
        return isSettled;
    }

    function winningOutcome() external view override returns (bool) {
        return winning;
    }

    function totalCollateral() external view override returns (uint256) {
        return total;
    }

    function yesShares(address account) external view override returns (uint256) {
        return yes[account];
    }

    function noShares(address account) external view override returns (uint256) {
        return no[account];
    }

    function setOperator(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (account == address(0)) revert ZeroAddress();
        operatorAccount = account;
        emit OperatorUpdated(account);
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        total += amount;
        yes[msg.sender] += amount;
        no[msg.sender] += amount;
        emit Deposited(msg.sender, amount);
    }

    function settle(bool outcome) external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        if (isSettled) revert AlreadySettled();
        isSettled = true;
        winning = outcome;
        emit Settled(outcome);
    }

    function redeem(bool outcome, uint256 shares) external override {
        if (!isSettled) revert NotSettled();
        if (outcome != winning) revert NotWinningOutcome();
        if (shares == 0) revert ZeroAmount();
        uint256 balance = outcome ? yes[msg.sender] : no[msg.sender];
        if (balance < shares) revert InsufficientShares();
        if (outcome) {
            yes[msg.sender] -= shares;
        } else {
            no[msg.sender] -= shares;
        }
        total -= shares;
        if (!token.transfer(msg.sender, shares)) revert TransferFailed();
        emit Redeemed(msg.sender, outcome, shares, shares);
    }

    function redeemBatch(address[] calldata accounts, bool[] calldata outcomes, uint256[] calldata shares) external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        if (!isSettled) revert NotSettled();
        if (accounts.length != outcomes.length || accounts.length != shares.length) revert LengthMismatch();
        uint256 count = accounts.length;
        uint256 payoutTotal = 0;
        for (uint256 i = 0; i < count; i++) {
            address account = accounts[i];
            bool outcome = outcomes[i];
            uint256 amount = shares[i];
            if (account == address(0)) revert ZeroAddress();
            if (amount == 0) revert ZeroAmount();
            if (outcome != winning) revert NotWinningOutcome();
            uint256 balance = outcome ? yes[account] : no[account];
            if (balance < amount) revert InsufficientShares();
            if (outcome) {
                yes[account] -= amount;
            } else {
                no[account] -= amount;
            }
            payoutTotal += amount;
        }
        total -= payoutTotal;
        for (uint256 i = 0; i < count; i++) {
            if (!token.transfer(accounts[i], shares[i])) revert TransferFailed();
        }
        emit BatchRedeemed(count, payoutTotal);
    }
}
