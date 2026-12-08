// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {IContract} from "./IContract.sol";

contract OpalReleaseVault is IContract {
    struct Position { uint256 collateral; uint256 debt; }
    struct Request { uint256 amount; uint256 repayment; }
    mapping(address => Position) private positions;
    mapping(address => Request) private requests;
    uint256 private available;

    function fund() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        available += msg.value;
        emit Funded(msg.sender, msg.value);
    }
    function open(uint256 loan) external payable override {
        if (msg.value == 0 || loan == 0) revert ZeroAmount();
        if (msg.value > type(uint128).max) revert LimitExceeded();
        if (positions[msg.sender].collateral != 0) revert PositionExists();
        if (loan > msg.value / 2) revert InvalidAmount();
        if (loan > available) revert InsufficientLiquidity();
        positions[msg.sender] = Position(msg.value, loan);
        available -= loan;
        (bool ok,) = msg.sender.call{value: loan}("");
        if (!ok) revert TransferFailed();
        emit Opened(msg.sender, msg.value, loan);
    }
    function requestRelease(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Position storage p = positions[msg.sender];
        if (p.collateral == 0) revert NoPosition();
        if (requests[msg.sender].amount != 0) revert RequestExists();
        if (amount > p.collateral) revert InvalidAmount();
        uint256 x = p.debt * amount;
        uint256 y = p.collateral;
        uint256 repayment = x / y;
        if (x % y != 0) repayment += 1;
        requests[msg.sender] = Request(amount, repayment);
        emit ReleaseRequested(msg.sender, amount, repayment);
    }
    function executeRelease() external payable override {
        Request memory r = requests[msg.sender];
        if (r.amount == 0) revert NoRequest();
        if (msg.value != r.repayment) revert IncorrectPayment();
        delete requests[msg.sender];
        Position storage p = positions[msg.sender];
        p.collateral -= r.amount;
        p.debt -= r.repayment;
        available += r.repayment;
        (bool ok,) = msg.sender.call{value: r.amount}("");
        if (!ok) revert TransferFailed();
        emit ReleaseExecuted(msg.sender, r.amount, r.repayment);
    }
    function cancelRelease() external override {
        if (requests[msg.sender].amount == 0) revert NoRequest();
        delete requests[msg.sender];
        emit ReleaseCancelled(msg.sender);
    }
    function position(address account) external view override returns (uint256 collateral, uint256 debt) {
        Position storage p = positions[account];
        return (p.collateral, p.debt);
    }
    function requestOf(address account) external view override returns (uint256 amount, uint256 repayment) {
        Request storage r = requests[account];
        return (r.amount, r.repayment);
    }
    function liquidity() external view override returns (uint256) { return available; }
}
