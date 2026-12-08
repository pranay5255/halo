// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RillOrderEscrow} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract TaxedToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function transfer(address to, uint256 amount) external returns (bool) {
        return move(msg.sender, to, amount);
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        return move(from, to, amount);
    }
    function move(address from, address to, uint256 amount) private returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount - amount / 10;
        return true;
    }
}

contract RillOrderEscrowPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testTaxedDepositsBackPartialSettlementAndRefund() external {
        TaxedToken t = new TaxedToken();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        address operator = address(0xC0FFEE);
        RillOrderEscrow e = new RillOrderEscrow(address(t), operator);
        t.mint(alice, 1000);
        t.mint(bob, 500);
        vm.prank(alice); e.deposit(1000);
        vm.prank(bob); e.deposit(500);
        require(e.balance(alice) == 900 && e.balance(bob) == 450, "credit must equal received tokens");
        vm.prank(alice); uint256 id = e.openOrder(bob, 800);
        vm.prank(operator); e.fill(id, 300);
        (, , uint256 remaining) = e.order(id);
        require(t.balanceOf(address(e)) >= e.balance(alice) + e.balance(bob) + remaining, "escrow liabilities exceed assets");
        vm.prank(alice); e.cancel(id);
        require(e.balance(alice) == 600 && e.balance(bob) == 750);
        vm.prank(alice); e.withdraw(600);
        vm.prank(bob); e.withdraw(750);
        require(t.balanceOf(address(e)) == 0 && e.balance(alice) == 0 && e.balance(bob) == 0);
    }
}
