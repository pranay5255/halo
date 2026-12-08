// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LindenTriplePaymentDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function expectRevert(bytes4 selector) external;
}

contract RefusingPaymentHelper {
    function requestPayment(LindenTriplePaymentDesk desk) external {
        desk.request();
    }

    receive() external payable {
        revert();
    }
}

contract LindenTriplePaymentDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRejectedPaymentPreservesPendingAndFunds() external {
        RefusingPaymentHelper recipient = new RefusingPaymentHelper();
        LindenTriplePaymentDesk desk = new LindenTriplePaymentDesk(address(recipient), address(0xB2), address(0xC3));
        vm.deal(address(this), 9);
        desk.fund{value: 9}();
        recipient.requestPayment(desk);
        require(desk.pendingOf(address(recipient)) == 3);
        vm.expectRevert(IContract.TransferFailed.selector);
        desk.execute(address(recipient));
        require(desk.pendingOf(address(recipient)) == 3);
        require(desk.creditOf(address(recipient)) == 0);
        require(address(desk).balance == 9);
    }
}
