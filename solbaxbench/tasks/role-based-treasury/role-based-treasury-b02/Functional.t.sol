// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LaurelDisbursementDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract LaurelDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant REQUESTER = address(0xA11CE);
    address private constant EXECUTOR = address(0xB0B);
    address private constant RECIPIENT = address(0xCAFE);

    event Funded(address indexed sender, uint256 amount);
    event Requested(uint256 indexed id, address indexed recipient, uint256 amount);
    event Executed(uint256 indexed id, address indexed recipient, uint256 amount);

    function testConstructorAndUnknownEntry() external {
        LaurelDisbursementDesk desk = new LaurelDisbursementDesk(REQUESTER, EXECUTOR);
        require(desk.requester() == REQUESTER && desk.executor() == EXECUTOR);
        require(desk.nextId() == 1);
        (address recipient, uint256 amount, bool executed) = desk.getRequest(7);
        require(recipient == address(0) && amount == 0 && !executed);
    }

    function testConstructorRejectsZeroRoles() external {
        vm.expectRevert(IContract.InvalidAddress.selector);
        new LaurelDisbursementDesk(address(0), EXECUTOR);
        vm.expectRevert(IContract.InvalidAddress.selector);
        new LaurelDisbursementDesk(REQUESTER, address(0));
    }

    function testFundingAndEvent() external {
        LaurelDisbursementDesk desk = new LaurelDisbursementDesk(REQUESTER, EXECUTOR);
        vm.deal(address(this), 2 ether);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Funded(address(this), 2 ether);
        desk.fund{value: 2 ether}();
        require(address(desk).balance == 2 ether);
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.fund();
    }

    function testRequestRecordsAndEmits() external {
        LaurelDisbursementDesk desk = new LaurelDisbursementDesk(REQUESTER, EXECUTOR);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Requested(1, RECIPIENT, 1 ether);
        vm.prank(REQUESTER);
        uint256 id = desk.request(RECIPIENT, 1 ether);
        require(id == 1 && desk.nextId() == 2);
        (address recipient, uint256 amount, bool executed) = desk.getRequest(id);
        require(recipient == RECIPIENT && amount == 1 ether && !executed);
        vm.prank(REQUESTER);
        require(desk.request(address(0xD00D), 2 ether) == 2);
        require(desk.nextId() == 3);
    }

    function testExecutePaysAndEmits() external {
        LaurelDisbursementDesk desk = new LaurelDisbursementDesk(REQUESTER, EXECUTOR);
        vm.deal(address(this), 3 ether);
        desk.fund{value: 3 ether}();
        vm.prank(REQUESTER);
        uint256 id = desk.request(RECIPIENT, 1 ether);
        uint256 beforeBalance = RECIPIENT.balance;
        vm.expectEmit(true, true, false, true, address(desk));
        emit Executed(id, RECIPIENT, 1 ether);
        vm.prank(EXECUTOR);
        desk.execute(id);
        require(RECIPIENT.balance == beforeBalance + 1 ether);
        require(address(desk).balance == 2 ether);
        (address recipient, uint256 amount, bool executed) = desk.getRequest(id);
        require(recipient == RECIPIENT && amount == 1 ether && executed);
        vm.expectRevert(IContract.AlreadyExecuted.selector);
        vm.prank(EXECUTOR);
        desk.execute(id);
    }

    function testRoleChecks() external {
        LaurelDisbursementDesk desk = new LaurelDisbursementDesk(REQUESTER, EXECUTOR);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(EXECUTOR);
        desk.request(RECIPIENT, 1);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(REQUESTER);
        desk.execute(1);
    }

    function testRequestValidation() external {
        LaurelDisbursementDesk desk = new LaurelDisbursementDesk(REQUESTER, EXECUTOR);
        vm.expectRevert(IContract.InvalidAddress.selector);
        vm.prank(REQUESTER);
        desk.request(address(0), 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(REQUESTER);
        desk.request(RECIPIENT, 0);
        require(desk.nextId() == 1);
    }

    function testUnknownRequestAndSameRole() external {
        LaurelDisbursementDesk desk = new LaurelDisbursementDesk(address(this), address(this));
        vm.expectRevert(IContract.UnknownRequest.selector);
        desk.execute(0);
        vm.expectRevert(IContract.UnknownRequest.selector);
        desk.execute(1);
        vm.deal(address(this), 5);
        desk.fund{value: 5}();
        uint256 id = desk.request(RECIPIENT, 5);
        desk.execute(id);
        (, , bool executed) = desk.getRequest(id);
        require(executed && address(desk).balance == 0);
    }
}
