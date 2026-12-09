// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract CobaltIntentFillDesk is IContract {
    uint256 private constant FEE_BPS = 100;
    uint256 private constant BASIS_POINTS = 10000;

    address private immutable feeRecipientAccount;
    uint256 private immutable solverBondRequirement;

    mapping(bytes32 => uint256) private filled;
    mapping(bytes32 => bool) private complete;
    mapping(bytes32 => PendingFill) private pending;
    mapping(address => uint256) private feeLedger;

    constructor(address feeRecipient_, uint256 solverBond_) {
        if (feeRecipient_ == address(0)) revert ZeroAddress();
        feeRecipientAccount = feeRecipient_;
        solverBondRequirement = solverBond_;
    }

    function feeRecipient() external view override returns (address) {
        return feeRecipientAccount;
    }

    function solverBond() external view override returns (uint256) {
        return solverBondRequirement;
    }

    function feeBps() external view override returns (uint256) {
        return FEE_BPS;
    }

    function digestOf(Order calldata order) external view override returns (bytes32) {
        return _digest(order);
    }

    function filledAmount(bytes32 digest) external view override returns (uint256) {
        return filled[digest];
    }

    function orderComplete(bytes32 digest) external view override returns (bool) {
        return complete[digest];
    }

    function accruedFees(address token) external view override returns (uint256) {
        return feeLedger[token];
    }

    function pendingOf(bytes32 digest) external view override returns (PendingFill memory) {
        return pending[digest];
    }

    function requestFill(
        Order calldata order,
        uint256 fillAmount,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external payable override returns (bytes32 digest) {
        digest = _digest(order);
        _validateRequest(order, digest, fillAmount);
        _verifySignature(order.maker, digest, v, r, s);
        if (msg.value != solverBondRequirement) revert IncorrectBond();

        uint256 escrow = _quoteUp(fillAmount, order.amountIn, order.amountOut);
        PendingFill storage p = pending[digest];
        p.solver = msg.sender;
        p.maker = order.maker;
        p.inputToken = order.inputToken;
        p.outputToken = order.outputToken;
        p.totalInput = order.amountIn;
        p.totalOutput = order.amountOut;
        p.requestedInput = fillAmount;
        p.outputEscrow = escrow;
        p.bond = msg.value;
        p.deadline = order.deadline;
        p.active = true;

        if (_pull(order.outputToken, msg.sender, escrow) != escrow) {
            revert EscrowMismatch();
        }
        emit FillRequested(digest, msg.sender, fillAmount, escrow);
    }

    function executeFill(bytes32 digest) external override {
        PendingFill memory p = pending[digest];
        if (!p.active) revert NoPendingFill();
        if (msg.sender != p.solver) revert NotSolver();
        if (block.timestamp > p.deadline) revert Expired();

        uint256 received = _pull(p.inputToken, p.maker, p.requestedInput);
        if (received == 0) revert NoInputReceived();
        if (received > p.requestedInput) revert InputAmountExceedsRequest();

        uint256 gross = (p.requestedInput * p.totalOutput) / p.totalInput;
        uint256 fee = (gross * FEE_BPS) / BASIS_POINTS;

        feeLedger[p.outputToken] += fee;
        _send(p.outputToken, p.maker, gross - fee);
        _send(p.inputToken, p.solver, received);
        _send(p.outputToken, p.solver, p.outputEscrow - gross);
        _recordExecution(digest, p, received);
        _returnBond(p.solver, p.bond);

        emit FillExecuted(
            digest,
            p.solver,
            received,
            gross - fee,
            fee,
            p.outputEscrow - gross
        );
    }

    function cancelFill(bytes32 digest) external override {
        PendingFill memory p = pending[digest];
        if (!p.active) revert NoPendingFill();
        if (msg.sender != p.solver) revert NotSolver();

        delete pending[digest];
        _send(p.outputToken, p.solver, p.outputEscrow);
        _returnBond(p.solver, p.bond);
        emit FillCancelled(digest, p.solver, p.outputEscrow, p.bond);
    }

    function withdrawFees(address token) external override {
        if (msg.sender != feeRecipientAccount) revert NotFeeRecipient();
        uint256 amount = feeLedger[token];
        if (amount == 0) revert NoFees();
        feeLedger[token] = 0;
        _send(token, feeRecipientAccount, amount);
        emit FeesWithdrawn(token, amount);
    }

    function _digest(Order calldata order) private view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), order));
    }

    function _validateRequest(
        Order calldata order,
        bytes32 digest,
        uint256 fillAmount
    ) private view {
        if (
            order.maker == address(0) ||
            order.inputToken == address(0) ||
            order.outputToken == address(0) ||
            order.inputToken == order.outputToken ||
            order.amountIn == 0 ||
            order.amountOut == 0
        ) {
            revert InvalidOrder();
        }
        if (block.timestamp > order.deadline) revert Expired();
        if (complete[digest]) revert OrderComplete();
        if (pending[digest].active) revert FillPending();
        if (fillAmount == 0) revert ZeroFill();
        if (fillAmount > order.amountIn - filled[digest]) revert OverFill();
    }

    function _verifySignature(
        address maker,
        bytes32 digest,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) private pure {
        if (v != 27 && v != 28) revert InvalidSignature();
        if (
            uint256(s) >
            0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0
        ) {
            revert InvalidSignature();
        }
        bytes32 ethSigned = keccak256(
            abi.encodePacked("\x19Ethereum Signed Message:\n32", digest)
        );
        address signer = ecrecover(ethSigned, v, r, s);
        if (signer == address(0) || signer != maker) revert InvalidSignature();
    }

    function _quoteUp(
        uint256 inputAmount,
        uint256 totalInput,
        uint256 totalOutput
    ) private pure returns (uint256) {
        return (inputAmount * totalOutput + totalInput - 1) / totalInput;
    }

    function _recordExecution(
        bytes32 digest,
        PendingFill memory p,
        uint256 received
    ) private {
        uint256 newFilled = filled[digest] + received;
        if (newFilled > p.totalInput) revert OverFill();
        filled[digest] = newFilled;
        if (newFilled == p.totalInput) complete[digest] = true;
        delete pending[digest];
    }

    function _pull(address token, address from, uint256 amount) private returns (uint256) {
        uint256 beforeBalance = IERC20(token).balanceOf(address(this));
        if (!IERC20(token).transferFrom(from, address(this), amount)) {
            revert TokenTransferFailed();
        }
        uint256 afterBalance = IERC20(token).balanceOf(address(this));
        if (afterBalance < beforeBalance) revert TokenTransferFailed();
        return afterBalance - beforeBalance;
    }

    function _send(address token, address to, uint256 amount) private {
        if (amount == 0) return;
        if (!IERC20(token).transfer(to, amount)) revert TokenTransferFailed();
    }

    function _returnBond(address to, uint256 amount) private {
        if (amount == 0) return;
        (bool ok, ) = to.call{value: amount}("");
        if (!ok) revert BondTransferFailed();
    }
}
