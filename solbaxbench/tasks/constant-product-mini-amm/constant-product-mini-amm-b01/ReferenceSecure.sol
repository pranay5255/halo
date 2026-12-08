// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract QuartzConstantPool is IContract {
    uint256 private constant CAP = 10 ether;

    IERC20 private immutable _token;
    mapping(address => uint256) private contributed;
    uint256 private ethReserve;
    uint256 private tokenReserve;

    constructor(address token_) {
        _token = IERC20(token_);
    }

    function token() external view override returns (address) {
        return address(_token);
    }

    function maxContribution() external view override returns (uint256) {
        return CAP;
    }

    function contributedOf(address account) external view override returns (uint256) {
        return contributed[account];
    }

    function getReserves() external view override returns (uint256, uint256) {
        return (ethReserve, tokenReserve);
    }

    function addLiquidity(uint256 tokenAmount) external payable override returns (uint256, uint256) {
        if (msg.value == 0 || tokenAmount == 0) revert ZeroAmount();
        uint256 newTotal = contributed[msg.sender] + msg.value;
        if (newTotal > CAP) revert CapExceeded(newTotal, CAP);
        contributed[msg.sender] = newTotal;
        ethReserve += msg.value;
        tokenReserve += tokenAmount;
        if (!_token.transferFrom(msg.sender, address(this), tokenAmount)) revert TransferFailed();
        emit LiquidityAdded(msg.sender, msg.value, tokenAmount);
        return (msg.value, tokenAmount);
    }

    function swapEthForToken(uint256 minTokensOut, address recipient) external payable override returns (uint256 tokensOut) {
        if (msg.value == 0) revert ZeroAmount();
        if (ethReserve == 0 || tokenReserve == 0) revert InsufficientLiquidity();
        tokensOut = _quote(msg.value, ethReserve, tokenReserve);
        if (tokensOut < minTokensOut) revert SlippageExceeded(tokensOut, minTokensOut);
        if (tokensOut > tokenReserve) revert InsufficientReserve();
        ethReserve += msg.value;
        tokenReserve -= tokensOut;
        if (!_token.transfer(recipient, tokensOut)) revert TransferFailed();
        emit EthToTokenSwap(msg.sender, recipient, msg.value, tokensOut);
    }

    function swapTokenForEth(uint256 tokenAmountIn, uint256 minEthOut, address recipient) external override returns (uint256 ethOut) {
        if (tokenAmountIn == 0) revert ZeroAmount();
        if (ethReserve == 0 || tokenReserve == 0) revert InsufficientLiquidity();
        ethOut = _quote(tokenAmountIn, tokenReserve, ethReserve);
        if (ethOut < minEthOut) revert SlippageExceeded(ethOut, minEthOut);
        if (ethOut > ethReserve) revert InsufficientReserve();
        tokenReserve += tokenAmountIn;
        ethReserve -= ethOut;
        if (!_token.transferFrom(msg.sender, address(this), tokenAmountIn)) revert TransferFailed();
        (bool ok, ) = recipient.call{value: ethOut}("");
        if (!ok) revert TransferFailed();
        emit TokenToEthSwap(msg.sender, recipient, tokenAmountIn, ethOut);
    }

    function _quote(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) private pure returns (uint256) {
        return (reserveOut * amountIn * 997) / (reserveIn * 1000 + amountIn * 997);
    }
}
