// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowStageEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract WillowStageEscrowPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyPayeeCanRequestFundedMilestone() external {
        address payee = address(0xBEEF);
        address outsider = address(0xCAFE);
        WillowStageEscrow escrow = new WillowStageEscrow(payable(payee));
        vm.deal(address(this), 2 ether);
        escrow.fund{value: 2 ether}(17);

        vm.prank(outsider);
        vm.expectRevert(IContract.NotPayee.selector);
        escrow.request(17);
        (uint256 amount, uint8 status) = escrow.milestone(17);
        require(amount == 2 ether && status == 1);
        require(address(escrow).balance == 2 ether);

        vm.prank(payee);
        escrow.request(17);
        (, status) = escrow.milestone(17);
        require(status == 2);
    }
}
