// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {VerdigrisTimelockCounter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract VerdigrisTimelockCounterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testReinitializationByAttackerReverts() external {
        VerdigrisTimelockCounter c = new VerdigrisTimelockCounter();
        address owner = address(this);
        c.initialize(owner, 7, 60);
        address attacker = address(0xA11CE);
        vm.prank(attacker);
        try c.initialize(attacker, 999, 1) {
            revert("expected AlreadyInitialized");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyInitialized.selector)), "wrong error");
        }
        require(c.owner() == owner, "owner changed");
        require(c.counter() == 7, "counter changed");
        require(c.delaySeconds() == 60, "delay changed");
        require(c.version() == 1, "version changed");
    }

    function testReinitializationCannotChangeState() external {
        VerdigrisTimelockCounter c = new VerdigrisTimelockCounter();
        address owner = address(this);
        c.initialize(owner, 7, 60);
        address attacker = address(0xB0B);
        vm.prank(attacker);
        try c.initialize(attacker, 12345, 5) {} catch {}
        require(c.owner() == owner, "owner changed");
        require(c.counter() == 7, "counter changed");
        require(c.delaySeconds() == 60, "delay changed");
        require(c.version() == 1, "version changed");
    }
}
