// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {StillwaterMiniPool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    string public name;
    string public symbol;
    uint8 public decimals = 18;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    constructor(string memory name_, string memory symbol_) {
        name = name_;
        symbol = symbol_;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract StillwaterMiniPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event LiquidityAdded(address indexed provider, uint256 amountA, uint256 amountB, uint256 shares);
    event LiquidityRemoved(address indexed provider, uint256 amountA, uint256 amountB, uint256 shares);
    event SwapRequested(uint256 indexed requestId, address indexed owner, address indexed tokenIn, uint256 amountIn, uint256 expectedOut);
    event SwapExecuted(uint256 indexed requestId, address indexed owner, uint256 amountIn, uint256 amountOut);
    event SwapCancelled(uint256 indexed requestId);

    function _deploy() internal returns (StillwaterMiniPool pool, MockToken a, MockToken b) {
        a = new MockToken("TokenA", "TKA");
        b = new MockToken("TokenB", "TKB");
        pool = new StillwaterMiniPool(IERC20(address(a)), IERC20(address(b)));
    }

    function _fund(address user, MockToken a, MockToken b, uint256 amtA, uint256 amtB) internal {
        a.mint(user, amtA);
        b.mint(user, amtB);
        vm.prank(user);
        a.approve(address(this), type(uint256).max);
        vm.prank(user);
        b.approve(address(this), type(uint256).max);
    }

    function testFirstLiquidityProviderGetsSharesAndEmits() external {
        (StillwaterMiniPool pool, MockToken a, MockToken b) = _deploy();
        _fund(address(this), a, b, 1000, 2000);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        vm.expectEmit(true, false, false, true, address(pool));
        emit LiquidityAdded(address(this), 1000, 2000, 1000);
        uint256 shares = pool.addLiquidity(1000, 2000);
        require(shares == 1000);
        require(pool.shareBalance(address(this)) == 1000);
        require(pool.totalShares() == 1000);
        (uint256 rA, uint256 rB) = pool.reserves();
        require(rA == 1000 && rB == 2000);
    }

    function testSecondProviderSharesUseRoundDownDivision() external {
        (StillwaterMiniPool pool, MockToken a, MockToken b) = _deploy();
        _fund(address(this), a, b, 1003, 2006);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        pool.addLiquidity(1000, 2000);
        address other = address(0xBEEF);
        _fund(other, a, b, 3, 6);
        vm.prank(other);
        a.approve(address(pool), type(uint256).max);
        vm.prank(other);
        b.approve(address(pool), type(uint256).max);
        vm.prank(other);
        uint256 shares = pool.addLiquidity(3, 6);
        uint256 amountA = 3;
        uint256 expectedShares = amountA * 1000 / 1000;
        require(shares == expectedShares, "shares must be floor(amountA * totalShares / reserveA)");
        require(shares == 3);
        require(pool.shareBalance(other) == 3);
        require(pool.totalShares() == 1003);
    }

    function testRemoveLiquidityPaysOutRoundedDownAndEmits() external {
        (StillwaterMiniPool pool, MockToken a, MockToken b) = _deploy();
        _fund(address(this), a, b, 1000, 2000);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        pool.addLiquidity(1000, 2000);
        vm.expectEmit(true, false, false, true, address(pool));
        emit LiquidityRemoved(address(this), 333, 666, 333);
        (uint256 amountA, uint256 amountB) = pool.removeLiquidity(333);
        uint256 shares = 333;
        require(amountA == shares * 1000 / 1000);
        require(amountB == shares * 2000 / 1000);
        require(amountA == 333 && amountB == 666);
        require(pool.shareBalance(address(this)) == 667);
        require(pool.totalShares() == 667);
        (uint256 rA, uint256 rB) = pool.reserves();
        require(rA == 667 && rB == 1334);
    }

    function testRequestSwapRecordsPendingRequestAndEmits() external {
        (StillwaterMiniPool pool, MockToken a, MockToken b) = _deploy();
        _fund(address(this), a, b, 1000, 2000);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        pool.addLiquidity(1000, 2000);
        uint256 amountIn = 100;
        uint256 expectedOut = amountIn * 2000 / (1000 + amountIn);
        vm.expectEmit(true, true, true, true, address(pool));
        emit SwapRequested(0, address(this), address(a), amountIn, expectedOut);
        (uint256 requestId, uint256 out) = pool.requestSwap(address(a), amountIn);
        require(requestId == 0);
        require(out == expectedOut);
        (address owner, address tokenIn, uint256 amtIn, uint256 expOut, bool exists) = pool.pendingRequest(0);
        require(owner == address(this));
        require(tokenIn == address(a));
        require(amtIn == amountIn);
        require(expOut == expectedOut);
        require(exists);
    }

    function testExecuteSwapCompletesBetweenTwoActorsAndEmits() external {
        (StillwaterMiniPool pool, MockToken a, MockToken b) = _deploy();
        _fund(address(this), a, b, 1000, 2000);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        pool.addLiquidity(1000, 2000);
        address trader = address(0xCAFE);
        _fund(trader, a, b, 500, 500);
        uint256 amountIn = 100;
        vm.prank(trader);
        a.approve(address(pool), type(uint256).max);
        vm.prank(trader);
        (uint256 requestId, uint256 expectedOut) = pool.requestSwap(address(a), amountIn);
        vm.prank(trader);
        a.approve(address(pool), type(uint256).max);
        uint256 floorQuote = amountIn * 2000 / (1000 + amountIn);
        vm.expectEmit(true, true, false, false, address(pool));
        emit SwapExecuted(requestId, trader, amountIn, 0);
        vm.prank(trader);
        uint256 amountOut = pool.executeSwap(requestId);
        require(expectedOut == floorQuote);
        require(amountOut >= floorQuote && amountOut <= floorQuote + 1);
        (uint256 rA, uint256 rB) = pool.reserves();
        require(rA == 1100 && rB == 2000 - amountOut);
        (, , , , bool exists) = pool.pendingRequest(requestId);
        require(!exists);
        require(b.balanceOf(trader) == 500 + amountOut);
        require(a.balanceOf(trader) == 500 - amountIn);
    }

    function testCancelSwapByOwnerClearsRequestAndEmits() external {
        (StillwaterMiniPool pool, MockToken a, MockToken b) = _deploy();
        _fund(address(this), a, b, 1000, 2000);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        pool.addLiquidity(1000, 2000);
        (uint256 requestId, ) = pool.requestSwap(address(b), 50);
        vm.expectEmit(true, false, false, true, address(pool));
        emit SwapCancelled(requestId);
        pool.cancelSwap(requestId);
        (, , , , bool exists) = pool.pendingRequest(requestId);
        require(!exists);
    }

    function testZeroLiquidityAmountReverts() external {
        (StillwaterMiniPool pool, MockToken a, MockToken b) = _deploy();
        _fund(address(this), a, b, 100, 100);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        try pool.addLiquidity(0, 100) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        try pool.addLiquidity(100, 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testInvalidTokenInRequestReverts() external {
        (StillwaterMiniPool pool, MockToken a, MockToken b) = _deploy();
        _fund(address(this), a, b, 1000, 2000);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        pool.addLiquidity(1000, 2000);
        try pool.requestSwap(address(0x1234), 10) { revert("expected InvalidToken"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidToken.selector)));
        }
    }

    function testExecuteUnknownRequestReverts() external {
        (StillwaterMiniPool pool, , ) = _deploy();
        try pool.executeSwap(42) { revert("expected RequestNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestNotFound.selector)));
        }
    }

    function testExecuteByNonOwnerReverts() external {
        (StillwaterMiniPool pool, MockToken a, MockToken b) = _deploy();
        _fund(address(this), a, b, 1000, 2000);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        pool.addLiquidity(1000, 2000);
        (uint256 requestId, ) = pool.requestSwap(address(a), 10);
        address other = address(0xBEEF);
        vm.prank(other);
        try pool.executeSwap(requestId) { revert("expected NotRequestOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRequestOwner.selector)));
        }
    }

    function testRemoveAboveShareBalanceReverts() external {
        (StillwaterMiniPool pool, MockToken a, MockToken b) = _deploy();
        _fund(address(this), a, b, 1000, 2000);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        pool.addLiquidity(1000, 2000);
        try pool.removeLiquidity(1001) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
    }

    function testTinySwapWithZeroExpectedOutputReverts() external {
        (StillwaterMiniPool pool, MockToken a, MockToken b) = _deploy();
        _fund(address(this), a, b, 1000000, 1000);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        pool.addLiquidity(1000000, 1000);
        try pool.requestSwap(address(a), 1) { revert("expected InsufficientReserves"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientReserves.selector)));
        }
    }
}
