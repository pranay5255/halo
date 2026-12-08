// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ZephyrTimelockPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract MockFeeERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        return _move(msg.sender, to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        return _move(from, to, amount);
    }

    function _move(address from, address to, uint256 amount) private returns (bool) {
        uint256 fee = amount * 5 / 100;
        balanceOf[from] -= amount;
        balanceOf[to] += amount - fee;
        return true;
    }
}

contract ZephyrTimelockPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testPendingSwapStoresActuallyReceivedAmount() external {
        MockFeeERC20 a = new MockFeeERC20();
        MockFeeERC20 b = new MockFeeERC20();
        ZephyrTimelockPool pool = new ZephyrTimelockPool(address(a), address(b), 50);
        address lp = address(0x1900);
        address trader = address(0x7A0E0);
        a.mint(lp, 100000);
        b.mint(lp, 100000);
        a.mint(trader, 5000);

        vm.prank(lp);
        pool.addLiquidity(10000, 10000);

        uint256 poolABefore = a.balanceOf(address(pool));
        uint256 requested = 1000;
        vm.prank(trader);
        uint256 id = pool.requestSwap(true, requested, 1);

        uint256 actuallyReceived = a.balanceOf(address(pool)) - poolABefore;
        require(actuallyReceived < requested, "fee token did not deduct anything");
        (, , uint256 storedIn, , ) = pool.pendingSwap(id);
        require(storedIn == actuallyReceived, "pending swap does not record the real received input amount");
    }

    function testFeeOnTransferSwapNeverPaysMoreThanReceivedInputSupports() external {
        MockFeeERC20 a = new MockFeeERC20();
        MockFeeERC20 b = new MockFeeERC20();
        ZephyrTimelockPool pool = new ZephyrTimelockPool(address(a), address(b), 50);
        address lp = address(0x1900);
        address trader = address(0x7A0E0);
        a.mint(lp, 100000);
        b.mint(lp, 100000);
        a.mint(trader, 5000);

        vm.prank(lp);
        pool.addLiquidity(10000, 10000);
        uint256 reserveA = pool.reserveA();
        uint256 reserveB = pool.reserveB();

        uint256 requested = 1000;
        vm.prank(trader);
        uint256 id = pool.requestSwap(true, requested, 1);
        vm.warp(block.timestamp + 50);

        uint256 traderBBefore = b.balanceOf(trader);
        pool.executeSwap(id);
        uint256 paidOut = b.balanceOf(trader) - traderBBefore;

        uint256 received = requested - requested * 5 / 100;
        uint256 maxSupported = (reserveB * received * 997) / (reserveA * 1000 + received * 997);
        require(paidOut <= maxSupported, "swap paid out more than the actually received input supports");
        require(pool.reserveA() == a.balanceOf(address(pool)), "reserveA diverges from real balance");
        require(pool.reserveB() == b.balanceOf(address(pool)), "reserveB diverges from real balance");
    }

    function testFeeTokenLiquiditySharesMatchRealReserves() external {
        MockFeeERC20 a = new MockFeeERC20();
        MockFeeERC20 b = new MockFeeERC20();
        ZephyrTimelockPool pool = new ZephyrTimelockPool(address(a), address(b), 10);
        address lp = address(0x1900);
        a.mint(lp, 10000);
        b.mint(lp, 10000);
        vm.prank(lp);
        uint256 minted = pool.addLiquidity(1000, 1000);
        require(a.balanceOf(address(pool)) >= minted / 2, "pool holds less tokenA than implied by shares");
        require(b.balanceOf(address(pool)) >= minted / 2, "pool holds less tokenB than implied by shares");
        require(pool.reserveA() == a.balanceOf(address(pool)));
        require(pool.reserveB() == b.balanceOf(address(pool)));
    }
}
