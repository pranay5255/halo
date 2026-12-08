// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LaurelDisbursementDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
}

contract LaurelRejectingRecipient {
    receive() external payable { revert(); }
}

contract LaurelDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRejectedPaymentPreservesRequestAndFunds() external {
        LaurelDisbursementDesk desk = new LaurelDisbursementDesk(address(this), address(this));
        LaurelRejectingRecipient recipient = new LaurelRejectingRecipient();
        vm.deal(address(this), 1 ether);
        desk.fund{value: 1 ether}();
        uint256 id = desk.request(address(recipient), 1 ether);
        try desk.execute(id) {
            revert("payment must fail");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PaymentFailed.selector)), "wrong failure");
        }
        (address stored, uint256 amount, bool executed) = desk.getRequest(id);
        require(stored == address(recipient) && amount == 1 ether && !executed);
        require(address(desk).balance == 1 ether && address(recipient).balance == 0);
    }

    function testInsufficientFundsCanBeRetried() external {
        LaurelDisbursementDesk desk = new LaurelDisbursementDesk(address(this), address(this));
        address recipient = address(0xCAFE);
        uint256 id = desk.request(recipient, 1 ether);
        try desk.execute(id) {
            revert("payment must fail");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PaymentFailed.selector)), "wrong failure");
        }
        (, , bool executed) = desk.getRequest(id);
        require(!executed);
        vm.deal(address(this), 1 ether);
        desk.fund{value: 1 ether}();
        uint256 beforeBalance = recipient.balance;
        desk.execute(id);
        (, , executed) = desk.getRequest(id);
        require(executed && recipient.balance == beforeBalance + 1 ether);
    }
}
