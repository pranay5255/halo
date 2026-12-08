// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowcrestVestingDesk} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 timestamp) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract VestingTestToken {
    mapping(address => uint256) public balanceOf;
    bool public failTransfers;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { failTransfers = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract WillowcrestFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant BENEFICIARY = address(0xBEEF);
    address private constant DESTINATION = address(0xCAFE);
    event Requested(address indexed destination, uint256 amount);
    event Cancelled(address indexed destination, uint256 amount);
    event Executed(address indexed destination, uint256 amount);

    function setupDesk() private returns (VestingTestToken token, WillowcrestVestingDesk desk) {
        vm.warp(1000);
        token = new VestingTestToken();
        desk = new WillowcrestVestingDesk(address(token), BENEFICIARY, 1000, 1000, 1100);
        token.mint(address(desk), 1000);
    }

    function testScheduleBoundariesAndGetters() external {
        (VestingTestToken token, WillowcrestVestingDesk desk) = setupDesk();
        require(desk.token() == address(token) && desk.beneficiary() == BENEFICIARY);
        require(desk.allocation() == 1000 && desk.start() == 1000 && desk.end() == 1100);
        require(desk.vested() == 0 && desk.released() == 0);
        (address destination, uint256 amount) = desk.pending();
        require(destination == address(0) && amount == 0);
        vm.warp(1025);
        require(desk.vested() == 250);
        vm.warp(1100);
        require(desk.vested() == 1000);
        vm.warp(1200);
        require(desk.vested() == 1000);
    }

    function testRequestAndPermissionlessExecution() external {
        (VestingTestToken token, WillowcrestVestingDesk desk) = setupDesk();
        vm.warp(1050);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Requested(DESTINATION, 300);
        vm.prank(BENEFICIARY);
        desk.request(DESTINATION, 300);
        (address destination, uint256 amount) = desk.pending();
        require(destination == DESTINATION && amount == 300);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Executed(DESTINATION, 300);
        vm.prank(address(0x1234));
        desk.execute();
        require(token.balanceOf(DESTINATION) == 300 && desk.released() == 300);
        (destination, amount) = desk.pending();
        require(destination == address(0) && amount == 0);
    }

    function testCancelAndReplaceRequest() external {
        (, WillowcrestVestingDesk desk) = setupDesk();
        vm.warp(1050);
        vm.prank(BENEFICIARY);
        desk.request(DESTINATION, 400);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Cancelled(DESTINATION, 400);
        vm.prank(BENEFICIARY);
        desk.cancel();
        require(desk.released() == 0);
        vm.prank(BENEFICIARY);
        desk.request(address(0xABCD), 500);
        (address destination, uint256 amount) = desk.pending();
        require(destination == address(0xABCD) && amount == 500);
    }

    function testMultiplePayoutsRespectReleased() external {
        (VestingTestToken token, WillowcrestVestingDesk desk) = setupDesk();
        vm.warp(1050);
        vm.prank(BENEFICIARY);
        desk.request(DESTINATION, 500);
        desk.execute();
        vm.prank(BENEFICIARY);
        vm.expectRevert(IContract.InsufficientVested.selector);
        desk.request(DESTINATION, 1);
        vm.warp(1100);
        vm.prank(BENEFICIARY);
        desk.request(BENEFICIARY, 500);
        desk.execute();
        require(desk.released() == 1000);
        require(token.balanceOf(DESTINATION) == 500 && token.balanceOf(BENEFICIARY) == 500);
    }

    function testInvalidRequestsAndPending() external {
        (, WillowcrestVestingDesk desk) = setupDesk();
        vm.warp(1050);
        vm.prank(BENEFICIARY);
        vm.expectRevert(IContract.InvalidRequest.selector);
        desk.request(address(0), 1);
        vm.prank(BENEFICIARY);
        vm.expectRevert(IContract.InvalidRequest.selector);
        desk.request(DESTINATION, 0);
        vm.prank(BENEFICIARY);
        vm.expectRevert(IContract.InsufficientVested.selector);
        desk.request(DESTINATION, 501);
        vm.prank(BENEFICIARY);
        desk.request(DESTINATION, 1);
        vm.prank(BENEFICIARY);
        vm.expectRevert(IContract.PendingExists.selector);
        desk.request(address(0), 0);
    }

    function testEmptyAndUnauthorizedCancel() external {
        (, WillowcrestVestingDesk desk) = setupDesk();
        vm.expectRevert(IContract.NoPending.selector);
        desk.execute();
        vm.prank(BENEFICIARY);
        vm.expectRevert(IContract.NoPending.selector);
        desk.cancel();
        vm.prank(address(0x1234));
        vm.expectRevert(IContract.NotBeneficiary.selector);
        desk.cancel();
    }

    function testTransferFailurePreservesRequest() external {
        (VestingTestToken token, WillowcrestVestingDesk desk) = setupDesk();
        vm.warp(1100);
        vm.prank(BENEFICIARY);
        desk.request(DESTINATION, 200);
        token.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        desk.execute();
        (address destination, uint256 amount) = desk.pending();
        require(destination == DESTINATION && amount == 200 && desk.released() == 0);
        token.setFail(false);
        desk.execute();
        require(token.balanceOf(DESTINATION) == 200 && desk.released() == 200);
    }

    function testInvalidSchedule() external {
        VestingTestToken token = new VestingTestToken();
        vm.expectRevert(IContract.InvalidSchedule.selector);
        new WillowcrestVestingDesk(address(token), BENEFICIARY, 100, 10, 10);
        vm.expectRevert(IContract.InvalidSchedule.selector);
        new WillowcrestVestingDesk(address(0), BENEFICIARY, 100, 10, 20);
        vm.expectRevert(IContract.InvalidSchedule.selector);
        new WillowcrestVestingDesk(address(token), address(0), 100, 10, 20);
        vm.expectRevert(IContract.InvalidSchedule.selector);
        new WillowcrestVestingDesk(address(token), BENEFICIARY, 0, 10, 20);
    }
}
