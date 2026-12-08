// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowExitLedger} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract WillowExitLedgerPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyOwnerMayExecutePendingExit() external {
        WillowExitLedger ledger = new WillowExitLedger();
        address alice = address(0xA11CE);
        address rogue = address(0xBAD);
        address recipient = address(0xB0B);
        vm.deal(alice, 2 ether);
        vm.prank(alice);
        ledger.deposit{value: 2 ether}();
        vm.prank(alice);
        ledger.requestExit(payable(recipient), 1 ether);
        uint256 balanceBefore = recipient.balance;
        vm.expectRevert(IContract.NotOwner.selector);
        vm.prank(rogue);
        ledger.executeExit(alice);
        (address to, uint256 amount) = ledger.pendingOf(alice);
        require(to == recipient && amount == 1 ether);
        require(ledger.creditOf(alice) == 1 ether);
        require(recipient.balance == balanceBefore);
        require(address(ledger).balance == 2 ether);
        vm.prank(alice);
        ledger.cancelExit();
        require(ledger.creditOf(alice) == 2 ether);
    }
}
