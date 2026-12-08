// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowVestingDesk} from "../src/Submission.sol";

interface Vm {
    function warp(uint256) external;
    function prank(address) external;
    function expectRevert(bytes4) external;
    function expectEmit(bool, bool, bool, bool, address) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    bool public fail;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { fail = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (fail) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract WillowVestingFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Requested(address indexed beneficiary, uint256 amount);
    event Executed(address indexed beneficiary, uint256 amount);

    function deploy() private returns (FunctionalToken token, WillowVestingDesk desk) {
        token = new FunctionalToken();
        desk = new WillowVestingDesk(address(token), address(this), 1000, 100, 100);
        token.mint(address(desk), 1000);
    }

    function testScheduleAndBoundaries() external {
        (FunctionalToken token, WillowVestingDesk desk) = deploy();
        (address t, address b, uint128 a, uint64 s, uint64 d) = desk.schedule();
        require(t == address(token) && b == address(this) && a == 1000 && s == 100 && d == 100);
        vm.warp(100);
        require(desk.vested() == 0);
        vm.warp(150);
        require(desk.vested() == 500);
        vm.warp(201);
        require(desk.vested() == 1000);
    }

    function testRequestAndExecuteEvents() external {
        (FunctionalToken token, WillowVestingDesk desk) = deploy();
        vm.warp(150);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Requested(address(this), 500);
        desk.request();
        require(desk.pending() == 500 && desk.paid() == 0);
        vm.warp(180);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Executed(address(this), 500);
        vm.prank(address(0xBEEF));
        desk.execute();
        require(desk.pending() == 0 && desk.paid() == 500);
        require(token.balanceOf(address(this)) == 500);
    }

    function testMultipleRequestsAndFullRelease() external {
        (FunctionalToken token, WillowVestingDesk desk) = deploy();
        vm.warp(130);
        desk.request();
        desk.execute();
        vm.warp(200);
        desk.request();
        require(desk.pending() == 700);
        desk.execute();
        require(desk.paid() == 1000 && token.balanceOf(address(this)) == 1000);
        vm.expectRevert(IContract.NothingAvailable.selector);
        desk.request();
    }

    function testOnlyBeneficiaryRequests() external {
        (, WillowVestingDesk desk) = deploy();
        vm.warp(150);
        vm.prank(address(0xBEEF));
        vm.expectRevert(IContract.NotBeneficiary.selector);
        desk.request();
        require(desk.pending() == 0);
    }

    function testEmptyAndDuplicateRequests() external {
        (, WillowVestingDesk desk) = deploy();
        vm.warp(100);
        vm.expectRevert(IContract.NothingAvailable.selector);
        desk.request();
        vm.expectRevert(IContract.NoRequest.selector);
        desk.execute();
        vm.warp(150);
        desk.request();
        vm.expectRevert(IContract.PendingRequest.selector);
        desk.request();
        require(desk.pending() == 500);
    }

    function testTransferFailurePreservesRequest() external {
        (FunctionalToken token, WillowVestingDesk desk) = deploy();
        vm.warp(150);
        desk.request();
        token.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        desk.execute();
        require(desk.pending() == 500 && desk.paid() == 0);
        token.setFail(false);
        desk.execute();
        require(token.balanceOf(address(this)) == 500 && desk.paid() == 500);
    }

    function testInvalidSchedule() external {
        FunctionalToken token = new FunctionalToken();
        vm.expectRevert(IContract.InvalidSchedule.selector);
        new WillowVestingDesk(address(0), address(this), 1000, 100, 100);
        vm.expectRevert(IContract.InvalidSchedule.selector);
        new WillowVestingDesk(address(token), address(0), 1000, 100, 100);
        vm.expectRevert(IContract.InvalidSchedule.selector);
        new WillowVestingDesk(address(token), address(this), 0, 100, 100);
        vm.expectRevert(IContract.InvalidSchedule.selector);
        new WillowVestingDesk(address(token), address(this), 1000, 100, 0);
    }
}
