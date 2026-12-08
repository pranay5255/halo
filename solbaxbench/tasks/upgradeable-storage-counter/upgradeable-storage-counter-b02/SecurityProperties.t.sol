// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowVersionCounter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract WillowVersionCounterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyCurrentOperatorCanMigrateWithPendingRequest() external {
        WillowVersionCounter c = new WillowVersionCounter();
        address operator_ = address(0xA11CE);
        address outsider = address(0xBAD);
        c.initialize(operator_, 41);
        vm.prank(operator_);
        c.requestIncrease(8);
        vm.prank(outsider);
        try c.initializeV2(outsider) {
            revert("unauthorized migration succeeded");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Unauthorized.selector)));
        }
        require(c.operator() == operator_ && c.version() == 1);
        require(c.count() == 41 && c.pendingIncrease() == 8);
        vm.prank(operator_);
        c.executeIncrease();
        require(c.count() == 49 && c.pendingIncrease() == 0);
    }
}
