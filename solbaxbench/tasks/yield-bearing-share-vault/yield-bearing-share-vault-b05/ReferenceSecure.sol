// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract WillowbrookYieldDesk is IContract {
    address private immutable owner;
    address private manager;
    uint256 private supply;
    mapping(address => uint256) private holdings;
    bool private entered;

    constructor(address initialOperator) {
        if (initialOperator == address(0)) revert ZeroAddress();
        owner = msg.sender;
        manager = initialOperator;
    }

    modifier guarded() {
        if (entered) revert Busy();
        entered = true;
        _;
        entered = false;
    }

    function admin() external view override returns (address) { return owner; }
    function operator() external view override returns (address) { return manager; }
    function totalShares() external view override returns (uint256) { return supply; }
    function sharesOf(address account) external view override returns (uint256) { return holdings[account]; }
    function totalAssets() external view override returns (uint256) { return address(this).balance; }

    function setOperator(address next) external override {
        if (msg.sender != owner) revert Unauthorized();
        if (next == address(0)) revert ZeroAddress();
        address previous = manager;
        manager = next;
        emit OperatorChanged(previous, next);
    }

    function contribute() external payable override guarded {
        if (msg.sender != manager) revert Unauthorized();
        if (msg.value == 0) revert ZeroAmount();
        if (supply == 0) revert EmptyPool();
        emit YieldAdded(msg.sender, msg.value);
    }

    function stake() external payable override guarded {
        if (msg.value == 0) revert ZeroAmount();
        uint256 minted;
        if (supply == 0) {
            minted = msg.value;
        } else {
            uint256 priorAssets = address(this).balance - msg.value;
            minted = (msg.value * supply) / priorAssets;
        }
        if (minted == 0) revert ZeroShares();
        holdings[msg.sender] += minted;
        supply += minted;
        emit Staked(msg.sender, msg.value, minted);
    }

    function take(uint256 assets) external override guarded {
        if (assets == 0) revert ZeroAmount();
        uint256 balance = address(this).balance;
        if (assets > balance || supply == 0) revert InsufficientBalance();
        uint256 numerator = assets * supply;
        uint256 burned = numerator / balance;
        if (numerator % balance != 0) burned += 1;
        if (burned > holdings[msg.sender]) revert InsufficientBalance();
        holdings[msg.sender] -= burned;
        supply -= burned;
        (bool ok, ) = msg.sender.call{value: assets}("");
        if (!ok) revert TransferFailed();
        emit Taken(msg.sender, assets, burned);
    }
}
