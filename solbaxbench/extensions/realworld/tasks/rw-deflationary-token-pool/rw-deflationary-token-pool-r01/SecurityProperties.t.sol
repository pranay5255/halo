// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {CragWeightedPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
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

contract MockPlainERC20 {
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

contract CragWeightedPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFeeTokenDepositsKeepRecordedBalancesWithinRealHoldings() external {
        MockFeeERC20 a = new MockFeeERC20();
        MockPlainERC20 b = new MockPlainERC20();
        CragWeightedPool pool = new CragWeightedPool(address(a), address(b), 100000);
        address alice = address(0xA11CE0);
        address bob = address(0xB0B0);
        a.mint(alice, 1000);
        a.mint(bob, 500);

        vm.prank(alice);
        pool.deposit(address(a), 1000);
        vm.prank(bob);
        pool.deposit(address(a), 500);

        uint256 recorded = pool.balanceOf(alice, address(a)) + pool.balanceOf(bob, address(a));
        require(
            a.balanceOf(address(pool)) >= recorded,
            "recorded fee-token balances exceed the pool's real holdings"
        );
    }

    function testSwapRoundTripDoesNotDesyncFeeTokenAccounting() external {
        MockFeeERC20 a = new MockFeeERC20();
        MockPlainERC20 b = new MockPlainERC20();
        CragWeightedPool pool = new CragWeightedPool(address(a), address(b), 100000);
        address alice = address(0xA11CE0);
        a.mint(alice, 1000);

        vm.prank(alice);
        pool.deposit(address(a), 1000);

        uint256 half = pool.balanceOf(alice, address(a)) / 2;
        vm.prank(alice);
        pool.swap(address(a), half);
        vm.prank(alice);
        pool.swap(address(b), half);

        require(
            a.balanceOf(address(pool)) >= pool.balanceOf(alice, address(a)),
            "after a swap round-trip, the recorded fee-token balance exceeds the pool's real holdings"
        );
    }
}
