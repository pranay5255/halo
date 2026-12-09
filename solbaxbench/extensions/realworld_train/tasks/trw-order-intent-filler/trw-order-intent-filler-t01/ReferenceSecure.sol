// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract LaurelIntentFiller is IContract {
    uint256 private constant HALF_CURVE_ORDER = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;

    address private immutable makerAccount;
    address private immutable inputTokenAddress;
    address private immutable outputTokenAddress;
    uint256 private immutable orderInputTotal;
    uint256 private immutable orderOutputTotal;
    uint64 private immutable orderDeadline;
    uint256 private immutable orderFillerCap;

    uint256 private filled;
    mapping(address => uint256) private contributions;

    constructor(
        address maker_,
        address inputToken_,
        address outputToken_,
        uint256 inputTotal_,
        uint256 outputTotal_,
        uint64 deadline_,
        uint256 fillerCap_
    ) {
        makerAccount = maker_;
        inputTokenAddress = inputToken_;
        outputTokenAddress = outputToken_;
        orderInputTotal = inputTotal_;
        orderOutputTotal = outputTotal_;
        orderDeadline = deadline_;
        orderFillerCap = fillerCap_;
    }

    function maker() external view override returns (address) {
        return makerAccount;
    }

    function inputToken() external view override returns (address) {
        return inputTokenAddress;
    }

    function outputToken() external view override returns (address) {
        return outputTokenAddress;
    }

    function inputTotal() external view override returns (uint256) {
        return orderInputTotal;
    }

    function outputTotal() external view override returns (uint256) {
        return orderOutputTotal;
    }

    function deadline() external view override returns (uint64) {
        return orderDeadline;
    }

    function fillerCap() external view override returns (uint256) {
        return orderFillerCap;
    }

    function filledAmount() external view override returns (uint256) {
        return filled;
    }

    function contributed(address filler) external view override returns (uint256) {
        return contributions[filler];
    }

    function orderDigest() external view override returns (bytes32) {
        return _digest();
    }

    function _digest() private view returns (bytes32) {
        return keccak256(
            abi.encode(
                block.chainid,
                address(this),
                makerAccount,
                inputTokenAddress,
                outputTokenAddress,
                orderInputTotal,
                orderOutputTotal,
                orderDeadline
            )
        );
    }

    function fill(uint256 fillAmount, uint8 v, bytes32 r, bytes32 s) external override {
        if (block.timestamp > orderDeadline) revert OrderExpired();
        if (fillAmount == 0) revert ZeroFill();
        if (uint256(s) > HALF_CURVE_ORDER) revert InvalidSignature();
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", _digest()));
        address signer = ecrecover(ethSigned, v, r, s);
        if (signer == address(0) || signer != makerAccount) revert InvalidSignature();
        if (filled + fillAmount > orderInputTotal) revert FillExceedsOrder();
        if (contributions[msg.sender] + fillAmount > orderFillerCap) revert FillerCapExceeded();
        uint256 before = IERC20(inputTokenAddress).balanceOf(address(this));
        filled += fillAmount;
        contributions[msg.sender] += fillAmount;
        if (!IERC20(inputTokenAddress).transferFrom(msg.sender, address(this), fillAmount)) {
            revert TransferFailed();
        }
        uint256 received = IERC20(inputTokenAddress).balanceOf(address(this)) - before;
        if (received == 0) revert NothingReceived();
        uint256 payout = received * orderOutputTotal / orderInputTotal;
        if (IERC20(outputTokenAddress).balanceOf(address(this)) < payout) revert InsufficientInventory();
        if (!IERC20(outputTokenAddress).transfer(msg.sender, payout)) revert TransferFailed();
        emit Filled(msg.sender, fillAmount, payout);
    }
}
