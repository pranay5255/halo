// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract StillwaterMiniPool is IContract {
    struct Request {
        address owner;
        address tokenIn;
        uint256 amountIn;
        uint256 expectedOut;
        bool exists;
    }

    IERC20 private immutable tokenA;
    IERC20 private immutable tokenB;
    uint256 private reserveA;
    uint256 private reserveB;
    uint256 private sharesTotal;
    uint256 private nextRequestId;
    mapping(address => uint256) private shareBalances;
    mapping(uint256 => Request) private requests;

    constructor(IERC20 tokenA_, IERC20 tokenB_) {
        tokenA = tokenA_;
        tokenB = tokenB_;
    }

    function addLiquidity(uint256 amountA, uint256 amountB) external override returns (uint256 shares) {
        if (amountA == 0 || amountB == 0) revert ZeroAmount();
        if (!tokenA.transferFrom(msg.sender, address(this), amountA)) revert TransferFailed();
        if (!tokenB.transferFrom(msg.sender, address(this), amountB)) revert TransferFailed();
        if (sharesTotal == 0) {
            shares = amountA;
        } else {
            shares = amountA * sharesTotal / reserveA;
        }
        if (shares == 0) revert InsufficientReserves();
        reserveA += amountA;
        reserveB += amountB;
        sharesTotal += shares;
        shareBalances[msg.sender] += shares;
        emit LiquidityAdded(msg.sender, amountA, amountB, shares);
    }

    function removeLiquidity(uint256 shares) external override returns (uint256 amountA, uint256 amountB) {
        if (shares == 0) revert ZeroAmount();
        if (shares > shareBalances[msg.sender]) revert InsufficientShares();
        amountA = shares * reserveA / sharesTotal;
        amountB = shares * reserveB / sharesTotal;
        shareBalances[msg.sender] -= shares;
        sharesTotal -= shares;
        reserveA -= amountA;
        reserveB -= amountB;
        if (!tokenA.transfer(msg.sender, amountA)) revert TransferFailed();
        if (!tokenB.transfer(msg.sender, amountB)) revert TransferFailed();
        emit LiquidityRemoved(msg.sender, amountA, amountB, shares);
    }

    function requestSwap(address tokenIn, uint256 amountIn) external override returns (uint256 requestId, uint256 expectedOut) {
        if (amountIn == 0) revert ZeroAmount();
        bool isA = tokenIn == address(tokenA);
        if (!isA && tokenIn != address(tokenB)) revert InvalidToken();
        uint256 reserveIn = isA ? reserveA : reserveB;
        uint256 reserveOut = isA ? reserveB : reserveA;
        expectedOut = amountIn * reserveOut / (reserveIn + amountIn);
        if (expectedOut == 0) revert InsufficientReserves();
        requestId = nextRequestId;
        nextRequestId += 1;
        requests[requestId] = Request({
            owner: msg.sender,
            tokenIn: tokenIn,
            amountIn: amountIn,
            expectedOut: expectedOut,
            exists: true
        });
        emit SwapRequested(requestId, msg.sender, tokenIn, amountIn, expectedOut);
    }

    function executeSwap(uint256 requestId) external override returns (uint256 amountOut) {
        Request storage request = requests[requestId];
        if (!request.exists) revert RequestNotFound();
        if (request.owner != msg.sender) revert NotRequestOwner();
        bool isA = request.tokenIn == address(tokenA);
        uint256 amountIn = request.amountIn;
        uint256 reserveIn = isA ? reserveA : reserveB;
        uint256 reserveOut = isA ? reserveB : reserveA;
        uint256 denominator = reserveIn + amountIn;
        amountOut = (amountIn * reserveOut + denominator - 1) / denominator;
        IERC20 tokenIn = isA ? tokenA : tokenB;
        IERC20 tokenOut = isA ? tokenB : tokenA;
        if (!tokenIn.transferFrom(msg.sender, address(this), amountIn)) revert TransferFailed();
        if (isA) {
            reserveA += amountIn;
            reserveB -= amountOut;
        } else {
            reserveB += amountIn;
            reserveA -= amountOut;
        }
        delete requests[requestId];
        if (!tokenOut.transfer(msg.sender, amountOut)) revert TransferFailed();
        emit SwapExecuted(requestId, msg.sender, amountIn, amountOut);
    }

    function cancelSwap(uint256 requestId) external override {
        Request storage request = requests[requestId];
        if (!request.exists) revert RequestNotFound();
        if (request.owner != msg.sender) revert NotRequestOwner();
        delete requests[requestId];
        emit SwapCancelled(requestId);
    }

    function reserves() external view override returns (uint256 reserveA_, uint256 reserveB_) {
        return (reserveA, reserveB);
    }

    function totalShares() external view override returns (uint256) {
        return sharesTotal;
    }

    function shareBalance(address account) external view override returns (uint256) {
        return shareBalances[account];
    }

    function pendingRequest(uint256 requestId) external view override returns (address owner, address tokenIn, uint256 amountIn, uint256 expectedOut, bool exists) {
        Request storage request = requests[requestId];
        return (request.owner, request.tokenIn, request.amountIn, request.expectedOut, request.exists);
    }
}
