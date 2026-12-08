// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MarigoldTokenDispatch} from "../src/Submission.sol";

interface Vm {
    function expectRevert(bytes4 selector) external;
}

contract FalseDispatchToken {
    function transfer(address, uint256) external pure returns (bool) {
        return false;
    }
}

contract RevertingDispatchToken {
    function transfer(address, uint256) external pure returns (bool) {
        revert();
    }
}

contract EmptyDispatchToken {
    fallback() external {}
}

contract MarigoldDispatchPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFalseReturnCannotConsumeAllowance() external {
        FalseDispatchToken token = new FalseDispatchToken();
        MarigoldTokenDispatch desk = new MarigoldTokenDispatch(address(token));
        desk.setOperator(address(this));
        desk.setAllowance(100);
        vm.expectRevert(IContract.TransferFailed.selector);
        desk.disburse(address(0xCAFE), 40);
        require(desk.allowance() == 100);
    }

    function testRevertingTokenCannotConsumeAllowance() external {
        RevertingDispatchToken token = new RevertingDispatchToken();
        MarigoldTokenDispatch desk = new MarigoldTokenDispatch(address(token));
        desk.setOperator(address(this));
        desk.setAllowance(100);
        vm.expectRevert(IContract.TransferFailed.selector);
        desk.disburse(address(0xCAFE), 40);
        require(desk.allowance() == 100);
    }

    function testEmptyReturnCannotConsumeAllowance() external {
        EmptyDispatchToken token = new EmptyDispatchToken();
        MarigoldTokenDispatch desk = new MarigoldTokenDispatch(address(token));
        desk.setOperator(address(this));
        desk.setAllowance(100);
        vm.expectRevert(IContract.TransferFailed.selector);
        desk.disburse(address(0xCAFE), 40);
        require(desk.allowance() == 100);
    }
}
