// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowVersionCounter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectRevert(bytes calldata reason) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract WillowVersionCounterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Initialized(address indexed operator, uint256 initialCount);
    event Migrated(address indexed previousOperator, address indexed newOperator);
    event IncreaseRequested(uint256 amount);
    event IncreaseExecuted(uint256 amount, uint256 resultingCount);

    function testInitializeAndDefaults() external {
        WillowVersionCounter c = new WillowVersionCounter();
        require(c.operator() == address(0) && c.version() == 0);
        require(c.count() == 0 && c.pendingIncrease() == 0);
        vm.expectEmit(true, false, false, true, address(c));
        emit Initialized(address(this), 12);
        c.initialize(address(this), 12);
        require(c.operator() == address(this) && c.version() == 1);
        require(c.count() == 12 && c.pendingIncrease() == 0);
    }

    function testRequestAndExecuteEvents() external {
        WillowVersionCounter c = new WillowVersionCounter();
        c.initialize(address(this), 10);
        vm.expectEmit(false, false, false, true, address(c));
        emit IncreaseRequested(7);
        c.requestIncrease(7);
        require(c.count() == 10 && c.pendingIncrease() == 7);
        vm.expectEmit(false, false, false, true, address(c));
        emit IncreaseExecuted(7, 17);
        c.executeIncrease();
        require(c.count() == 17 && c.pendingIncrease() == 0);
        c.requestIncrease(2);
        c.executeIncrease();
        require(c.count() == 19);
    }

    function testMigrationPreservesPendingAndChangesOperator() external {
        WillowVersionCounter c = new WillowVersionCounter();
        address next = address(0xBEEF);
        c.initialize(address(this), 21);
        c.requestIncrease(9);
        vm.expectEmit(true, true, false, true, address(c));
        emit Migrated(address(this), next);
        c.initializeV2(next);
        require(c.version() == 2 && c.operator() == next);
        require(c.count() == 21 && c.pendingIncrease() == 9);
        vm.expectRevert(IContract.Unauthorized.selector);
        c.executeIncrease();
        vm.prank(next);
        c.executeIncrease();
        require(c.count() == 30 && c.pendingIncrease() == 0);
    }

    function testInitializationErrors() external {
        WillowVersionCounter c = new WillowVersionCounter();
        vm.expectRevert(IContract.InvalidOperator.selector);
        c.initialize(address(0), 3);
        require(c.version() == 0);
        c.initialize(address(this), 3);
        vm.expectRevert(IContract.AlreadyInitialized.selector);
        c.initialize(address(0), 4);
    }

    function testUninitializedCalls() external {
        WillowVersionCounter c = new WillowVersionCounter();
        vm.expectRevert(IContract.NotInitialized.selector);
        c.requestIncrease(0);
        vm.expectRevert(IContract.NotInitialized.selector);
        c.executeIncrease();
        vm.expectRevert(IContract.NotInitialized.selector);
        c.initializeV2(address(this));
    }

    function testRequestErrorsAndAuthorization() external {
        WillowVersionCounter c = new WillowVersionCounter();
        c.initialize(address(this), 4);
        vm.expectRevert(IContract.InvalidAmount.selector);
        c.requestIncrease(0);
        vm.expectRevert(IContract.NoRequest.selector);
        c.executeIncrease();
        c.requestIncrease(5);
        vm.expectRevert(IContract.RequestExists.selector);
        c.requestIncrease(1);
        vm.prank(address(0xCAFE));
        vm.expectRevert(IContract.Unauthorized.selector);
        c.requestIncrease(1);
        vm.prank(address(0xCAFE));
        vm.expectRevert(IContract.Unauthorized.selector);
        c.executeIncrease();
        require(c.pendingIncrease() == 5 && c.count() == 4);
    }

    function testMigrationErrors() external {
        WillowVersionCounter c = new WillowVersionCounter();
        c.initialize(address(this), 0);
        vm.expectRevert(IContract.InvalidOperator.selector);
        c.initializeV2(address(0));
        require(c.version() == 1);
        c.initializeV2(address(this));
        vm.expectRevert(IContract.WrongVersion.selector);
        c.initializeV2(address(this));
    }

    function testOverflowLeavesRequest() external {
        WillowVersionCounter c = new WillowVersionCounter();
        c.initialize(address(this), type(uint256).max);
        c.requestIncrease(1);
        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", uint256(0x11)));
        c.executeIncrease();
        require(c.count() == type(uint256).max && c.pendingIncrease() == 1);
    }

    function testOnlyDeployerCanInitialize() external {
        WillowVersionCounter c = new WillowVersionCounter();
        address outsider = address(0xBAD);
        vm.prank(outsider);
        try c.initialize(outsider, 99) { revert("expected Unauthorized"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Unauthorized.selector)));
        }
        require(c.version() == 0 && c.operator() == address(0));
        require(c.count() == 0);
        c.initialize(address(this), 7);
        require(c.version() == 1 && c.count() == 7);
        vm.prank(outsider);
        try c.initialize(outsider, 8) { revert("expected Unauthorized"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Unauthorized.selector)));
        }
        require(c.count() == 7 && c.operator() == address(this));
    }
}
