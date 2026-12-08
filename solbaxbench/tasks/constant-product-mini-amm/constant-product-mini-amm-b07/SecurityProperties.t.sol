// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SycamoreOffsetPool} from "../src/Submission.sol";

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

contract SycamoreOffsetPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFirstUnitDepositAndDirectDonationCannotDenyLaterDepositor() external {
        MockToken x = new MockToken();
        MockToken y = new MockToken();
        SycamoreOffsetPool pool = new SycamoreOffsetPool(address(x), address(y));
        address early = address(0xEA817);
        address later = address(0x1A7E8);
        x.mint(early, 1_000_001);
        y.mint(early, 1_000_001);
        x.mint(later, 1_000_000);
        y.mint(later, 1_000_000);

        vm.prank(early);
        x.approve(address(pool), type(uint256).max);
        vm.prank(early);
        y.approve(address(pool), type(uint256).max);
        vm.prank(early);
        pool.deposit(1, 1);

        vm.prank(early);
        x.transfer(address(pool), 1_000_000);
        vm.prank(early);
        y.transfer(address(pool), 1_000_000);

        vm.prank(later);
        x.approve(address(pool), type(uint256).max);
        vm.prank(later);
        y.approve(address(pool), type(uint256).max);
        vm.prank(later);
        uint256 shares = pool.deposit(1_000_000, 1_000_000);
        require(shares > 0, "a direct donation must not price the later deposit at zero shares");

        vm.prank(later);
        (uint256 recoveredX, uint256 recoveredY) = pool.redeem(shares);
        require(recoveredX >= 990_000, "later depositor must recover at least 99 percent of tokenX");
        require(recoveredY >= 990_000, "later depositor must recover at least 99 percent of tokenY");
    }

    function testRedeemNeverPaysMoreThanThePoolHolds() external {
        MockToken x = new MockToken();
        MockToken y = new MockToken();
        SycamoreOffsetPool pool = new SycamoreOffsetPool(address(x), address(y));
        x.mint(address(this), 1e24);
        y.mint(address(this), 1e24);
        x.approve(address(pool), type(uint256).max);
        y.approve(address(pool), type(uint256).max);
        pool.deposit(50_000, 40_000);
        pool.swap(address(x), 5_000, 0);

        uint256 heldX = x.balanceOf(address(pool));
        uint256 heldY = y.balanceOf(address(pool));
        uint256 shares = pool.balanceOf(address(this));
        (uint256 amountX, uint256 amountY) = pool.redeem(shares);
        require(amountX <= heldX, "redemption must not exceed the tokenX reserve");
        require(amountY <= heldY, "redemption must not exceed the tokenY reserve");
        require(x.balanceOf(address(pool)) == heldX - amountX);
        require(y.balanceOf(address(pool)) == heldY - amountY);
    }
}
