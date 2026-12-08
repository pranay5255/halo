// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IERC20Permit} from "./IContract.sol";

contract QuartzPermitDepositRouter is IContract {
    struct Request {
        address user;
        address token;
        uint256 amount;
        uint256 deadline;
        uint8 v;
        bytes32 r;
        bytes32 s;
        uint256 executeAfter;
        bool executed;
    }

    mapping(uint256 => Request) private requests;
    mapping(address => mapping(address => uint256)) private vaultBalances;
    mapping(address => uint256) private totals;
    uint256 private nextRequestId;

    function DELAY() external view override returns (uint256) {
        return 1 days;
    }

    function requestDeposit(address user, address token, uint256 amount, uint256 deadline, uint8 v, bytes32 r, bytes32 s) external override returns (uint256 requestId) {
        if (user == address(0) || token == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        requestId = nextRequestId;
        nextRequestId += 1;
        requests[requestId] = Request({
            user: user,
            token: token,
            amount: amount,
            deadline: deadline,
            v: v,
            r: r,
            s: s,
            executeAfter: block.timestamp + 1 days,
            executed: false
        });
        emit DepositRequested(requestId, user, token, amount, block.timestamp + 1 days);
    }

    function executeDeposit(uint256 requestId) external override {
        Request storage req = requests[requestId];
        if (req.user == address(0)) revert UnknownRequest();
        if (req.executed) revert AlreadyExecuted();
        if (block.timestamp < req.executeAfter) revert NotReady();
        req.executed = true;
        _permit(req.token, req.user, req.amount, req.deadline, req.v, req.r, req.s);
        _transferFrom(req.token, req.user, req.amount);
        vaultBalances[req.token][req.user] += req.amount;
        totals[req.token] += req.amount;
        emit DepositExecuted(requestId, req.user, req.token, req.amount);
    }

    function balanceOf(address token, address user) external view override returns (uint256) {
        return vaultBalances[token][user];
    }

    function totalDeposited(address token) external view override returns (uint256) {
        return totals[token];
    }

    function getRequest(uint256 requestId) external view override returns (address user, address token, uint256 amount, uint256 deadline, uint256 executeAfter, bool executed) {
        Request storage req = requests[requestId];
        return (req.user, req.token, req.amount, req.deadline, req.executeAfter, req.executed);
    }

    function _permit(address token, address user, uint256 amount, uint256 deadline, uint8 v, bytes32 r, bytes32 s) private {
        (bool ok, bytes memory data) = token.call(
            abi.encodeWithSelector(IERC20Permit.permit.selector, user, address(this), amount, deadline, v, r, s)
        );
        if (!ok || data.length < 32 || !abi.decode(data, (bool))) revert PermitFailed();
    }

    function _transferFrom(address token, address user, uint256 amount) private {
        (bool ok, bytes memory data) = token.call(
            abi.encodeWithSelector(IERC20.transferFrom.selector, user, address(this), amount)
        );
        if (!ok || (data.length > 0 && !abi.decode(data, (bool)))) revert TransferFailed();
    }
}
