// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {QuartzTierPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract QuartzTierPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testSwapSkewCannotDiluteSecondDepositor() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        QuartzTierPool pool = new QuartzTierPool(address(a), address(b));
        address first = address(0xF1257A);
        address second = address(0x5EC0D);
        a.mint(first, 4000);
        b.mint(first, 4000);
        a.mint(second, 4000);
        b.mint(second, 4000);

        vm.prank(first);
        pool.deposit(400, 400);

        vm.prank(first);
        pool.swap(address(a), 200, 0);
        require(pool.reserveA() != pool.reserveB(), "swap must skew the reserves");

        uint256 depositA = 400;
        uint256 depositB = depositA * pool.reserveB() / pool.reserveA() + 1;

        vm.prank(second);
        uint256 minted = pool.deposit(depositA, depositB);
        require(minted > 0, "a skewed pool must still mint shares for a proportional deposit");

        vm.prank(second);
        (uint256 amountA, uint256 amountB) = pool.redeem(minted);
        require(amountA >= depositA * 99 / 100, "second depositor must recover at least 99 percent of tokenA");
        require(amountB >= depositB * 99 / 100, "second depositor must recover at least 99 percent of tokenB");
    }

    function testDirectDonationCannotDiluteSecondDepositor() external {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        QuartzTierPool pool = new QuartzTierPool(address(a), address(b));
        address first = address(0xF1257A);
        address second = address(0x5EC0D);
        a.mint(first, 1e21 + 1);
        b.mint(first, 1);
        a.mint(second, 1000);
        b.mint(second, 1000);

        vm.prank(first);
        pool.deposit(1, 1);

        vm.prank(first);
        a.transfer(address(pool), 1e21);

        vm.prank(second);
        uint256 minted = pool.deposit(1000, 1000);
        require(minted > 0, "a direct donation must not deny the later deposit");

        vm.prank(second);
        (uint256 amountA, uint256 amountB) = pool.redeem(minted);
        require(amountA >= 990, "later depositor must recover at least 99 percent of tokenA");
        require(amountB >= 990, "later depositor must recover at least 99 percent of tokenB");
    }
}
