// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MarshlightFlashDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract RejectingDeskBorrower {
    function onFlashLoan(address, uint256, uint256, bytes calldata) external payable {
        revert("callback rejected");
    }
}

contract MarshlightFlashDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testCallbackRejectionCannotBeReportedAsLoan() external {
        address operator = address(0xBEEF);
        MarshlightFlashDesk desk = new MarshlightFlashDesk(operator, 0);
        RejectingDeskBorrower borrower = new RejectingDeskBorrower();
        vm.deal(address(this), 10 ether);
        desk.fund{value: 10 ether}();
        vm.prank(operator);
        vm.expectRevert(IContract.CallbackFailed.selector);
        desk.lend(address(borrower), 1 ether, "");
        require(address(desk).balance == 10 ether);
    }
}
