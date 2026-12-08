// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "../src/IContract.sol";
import {StillwaterMiniPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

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

contract StillwaterMiniPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _setup() internal returns (StillwaterMiniPool pool, MockToken a, MockToken b, address trader) {
        a = new MockToken();
        b = new MockToken();
        pool = new StillwaterMiniPool(IERC20(address(a)), IERC20(address(b)));
        a.mint(address(this), 1000);
        b.mint(address(this), 2000);
        a.approve(address(pool), type(uint256).max);
        b.approve(address(pool), type(uint256).max);
        pool.addLiquidity(1000, 2000);
        trader = address(0xCAFE);
        a.mint(trader, 500);
        vm.prank(trader);
        a.approve(address(pool), type(uint256).max);
    }

    function testExecutedOutputNeverExceedsFloorQuote() external {
        (StillwaterMiniPool pool, MockToken a, , address trader) = _setup();
        uint256 amountIn = 3;
        vm.prank(trader);
        (uint256 requestId, ) = pool.requestSwap(address(a), amountIn);
        vm.prank(trader);
        uint256 amountOut = pool.executeSwap(requestId);
        (uint256 rA, ) = pool.reserves();
        uint256 reserveInBefore = rA - amountIn;
        uint256 reserveOutBefore = 2000;
        require(
            amountOut * (reserveInBefore + amountIn) <= amountIn * reserveOutBefore,
            "executed output must not exceed the floor-rounded constant-product quote"
        );
    }

    function testExecutedOutputMatchesRecordedExpectedOut() external {
        (StillwaterMiniPool pool, MockToken a, , address trader) = _setup();
        uint256 amountIn = 3;
        vm.prank(trader);
        (uint256 requestId, uint256 expectedOut) = pool.requestSwap(address(a), amountIn);
        vm.prank(trader);
        uint256 amountOut = pool.executeSwap(requestId);
        uint256 floorQuote = amountIn * 2000 / (1000 + amountIn);
        require(amountOut <= expectedOut, "execution must never pay more than the recorded floor quote");
        require(amountOut == floorQuote, "execution must use rounding-down division");
    }

    function testPoolRemainsSolventAfterExecution() external {
        (StillwaterMiniPool pool, MockToken a, MockToken b, address trader) = _setup();
        uint256 amountIn = 3;
        vm.prank(trader);
        (uint256 requestId, ) = pool.requestSwap(address(a), amountIn);
        vm.prank(trader);
        uint256 amountOut = pool.executeSwap(requestId);
        (uint256 rA, uint256 rB) = pool.reserves();
        uint256 productBefore = 1000 * 2000;
        uint256 productAfter = rA * rB;
        require(productAfter + productBefore / 1000 >= productBefore, "constant product must not decrease materially");
        require(b.balanceOf(address(pool)) >= rB, "pool token balance must cover reserves");
        require(a.balanceOf(address(pool)) >= rA, "pool token balance must cover reserves");
        require(amountOut > 0, "execution must pay a positive amount");
    }
}
