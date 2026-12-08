// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HawthornCrewSplitter} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
}

contract RefusingRecipient {
    receive() external payable { revert(); }
}

contract HawthornCrewPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRefusedPaymentPreservesCreditAndFunds() external {
        RefusingRecipient refusing = new RefusingRecipient();
        address operator = address(0xB0B);
        address[3] memory group = [address(refusing), address(0xB1), address(0xC1)];
        HawthornCrewSplitter s = new HawthornCrewSplitter(operator, group);
        vm.deal(address(this), 8);
        s.deposit{value: 8}();
        vm.prank(operator);
        (bool ok, bytes memory reason) = address(s).call(abi.encodeCall(IContract.pay, (0)));
        require(!ok, "failed payment must revert");
        require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PaymentFailed.selector)), "wrong error");
        require(s.credit(0) == 4 && s.credit(1) == 2 && s.credit(2) == 2, "credits changed");
        require(address(s).balance == 8 && address(refusing).balance == 0, "funds changed");
    }
}
