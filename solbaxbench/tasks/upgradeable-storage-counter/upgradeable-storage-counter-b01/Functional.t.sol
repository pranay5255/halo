// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ThornwickVersionCounter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract ThornwickVersionCounterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Incremented(address indexed caller, uint256 amount, uint256 count, uint256 version);
    event VersionRequested(uint256 version);
    event VersionExecuted(uint256 previousVersion, uint256 newVersion);

    function testInitialState() external {
        ThornwickVersionCounter c = new ThornwickVersionCounter();
        require(c.admin() == address(this));
        require(c.count() == 0 && c.version() == 1 && c.pendingVersion() == 0);
    }

    function testMultipleActorsIncrementAndEmit() external {
        ThornwickVersionCounter c = new ThornwickVersionCounter();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.expectEmit(true, false, false, true, address(c));
        emit Incremented(alice, 3, 3, 1);
        vm.prank(alice);
        c.increment(3);
        vm.prank(bob);
        c.increment(4);
        require(c.count() == 7);
    }

    function testRequestRecordsIntermediateState() external {
        ThornwickVersionCounter c = new ThornwickVersionCounter();
        c.increment(5);
        vm.expectEmit(false, false, false, true, address(c));
        emit VersionRequested(2);
        c.requestVersion(2);
        require(c.pendingVersion() == 2 && c.version() == 1 && c.count() == 5);
        c.increment(3);
        require(c.count() == 8);
    }

    function testExecutePreservesCounterAndChangesRule() external {
        ThornwickVersionCounter c = new ThornwickVersionCounter();
        c.increment(5);
        c.requestVersion(2);
        vm.expectEmit(false, false, false, true, address(c));
        emit VersionExecuted(1, 2);
        c.executeVersion();
        require(c.pendingVersion() == 0 && c.version() == 2 && c.count() == 5);
        vm.prank(address(0xB0B));
        c.increment(3);
        require(c.count() == 11);
    }

    function testChangeBackToFirstVersion() external {
        ThornwickVersionCounter c = new ThornwickVersionCounter();
        c.requestVersion(2);
        c.executeVersion();
        c.increment(4);
        c.requestVersion(1);
        c.executeVersion();
        c.increment(2);
        require(c.version() == 1 && c.pendingVersion() == 0 && c.count() == 10);
    }

    function testZeroIncrementReverts() external {
        ThornwickVersionCounter c = new ThornwickVersionCounter();
        vm.expectRevert(IContract.ZeroAmount.selector);
        c.increment(0);
    }

    function testInvalidAndSameVersionRevert() external {
        ThornwickVersionCounter c = new ThornwickVersionCounter();
        vm.expectRevert(IContract.InvalidVersion.selector);
        c.requestVersion(0);
        vm.expectRevert(IContract.InvalidVersion.selector);
        c.requestVersion(3);
        vm.expectRevert(IContract.SameVersion.selector);
        c.requestVersion(1);
    }

    function testPendingAndMissingRequestRevert() external {
        ThornwickVersionCounter c = new ThornwickVersionCounter();
        vm.expectRevert(IContract.NoPendingChange.selector);
        c.executeVersion();
        c.requestVersion(2);
        vm.expectRevert(IContract.PendingChange.selector);
        c.requestVersion(0);
        require(c.pendingVersion() == 2 && c.version() == 1);
    }

    function testUnauthorizedRequestRevertsBeforeValidation() external {
        ThornwickVersionCounter c = new ThornwickVersionCounter();
        vm.prank(address(0xA11CE));
        vm.expectRevert(IContract.NotAdmin.selector);
        c.requestVersion(0);
    }
}
