// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract BrambleDepositDesk is IContract {
    struct Request {
        address requester;
        address token;
        uint256 amount;
        bool executed;
    }

    address private immutable owner;
    mapping(address => bool) private allowedTokens;
    mapping(bytes32 => Request) private requests;
    mapping(address => uint256) private nonces;
    mapping(address => mapping(address => uint256)) private balances;

    constructor() {
        owner = msg.sender;
    }

    function setTokenAllowed(address token, bool allowed) external override {
        if (msg.sender != owner) revert NotOwner();
        allowedTokens[token] = allowed;
        emit TokenWhitelisted(token, allowed);
    }

    function requestDeposit(address token, uint256 amount) external override returns (bytes32 requestId) {
        if (!allowedTokens[token]) revert TokenNotAllowed(token);
        if (amount == 0) revert ZeroAmount();
        requestId = keccak256(abi.encodePacked(msg.sender, token, nonces[msg.sender]));
        nonces[msg.sender] += 1;
        requests[requestId] = Request({requester: msg.sender, token: token, amount: amount, executed: false});
        emit DepositRequested(requestId, msg.sender, token, amount);
    }

    function executeDeposit(bytes32 requestId) external override {
        Request storage r = requests[requestId];
        if (r.requester == address(0)) revert UnknownRequest(requestId);
        if (r.executed) revert AlreadyExecuted(requestId);
        if (r.requester != msg.sender) revert NotRequester();
        if (address(r.token).code.length == 0) revert TokenHasNoCode(r.token);
        r.executed = true;
        balances[r.requester][r.token] += r.amount;
        (bool ok, bytes memory ret) = r.token.call(
            abi.encodeWithSelector(IERC20.transferFrom.selector, msg.sender, address(this), r.amount)
        );
        if (!ok) revert TransferFailed(r.token);
        if (ret.length != 0) {
            if (!abi.decode(ret, (bool))) revert TransferFailed(r.token);
        }
        emit DepositExecuted(requestId, r.requester, r.token, r.amount);
    }

    function isTokenAllowed(address token) external view override returns (bool) {
        return allowedTokens[token];
    }

    function depositBalanceOf(address user, address token) external view override returns (uint256) {
        return balances[user][token];
    }

    function pendingRequest(bytes32 requestId) external view override returns (address requester, address token, uint256 amount, bool executed) {
        Request storage r = requests[requestId];
        return (r.requester, r.token, r.amount, r.executed);
    }
}
