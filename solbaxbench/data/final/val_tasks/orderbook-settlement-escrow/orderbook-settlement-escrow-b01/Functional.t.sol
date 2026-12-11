// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MallowFillDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 amount) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MallowFillDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event OrderOpened(uint256 indexed id, address indexed buyer, address indexed seller, uint256 amount);
    event FillRequested(uint256 indexed id, uint256 amount);
    event FillExecuted(uint256 indexed id, uint256 amount);
    receive() external payable {}

    function testOpenAndEvent() external {
        MallowFillDesk desk = new MallowFillDesk();
        vm.deal(address(this), 3 ether);
        vm.expectEmit(true, true, true, true, address(desk));
        emit OrderOpened(1, address(this), address(0xBEEF), 3 ether);
        require(desk.openOrder{value: 3 ether}(address(0xBEEF)) == 1);
        (address buyer, address seller, uint256 remaining, uint256 pending) = desk.orderInfo(1);
        require(buyer == address(this) && seller == address(0xBEEF));
        require(remaining == 3 ether && pending == 0);
    }

    function testPartialFillAndEvents() external {
        MallowFillDesk desk = new MallowFillDesk();
        address seller = address(0xBEEF);
        vm.deal(address(this), 3 ether);
        desk.openOrder{value: 3 ether}(seller);
        vm.expectEmit(true, false, false, true, address(desk));
        emit FillRequested(1, 1 ether);
        vm.prank(seller);
        desk.requestFill(1, 1 ether);
        (,, uint256 remaining, uint256 pending) = desk.orderInfo(1);
        require(remaining == 2 ether && pending == 1 ether);
        uint256 beforeBalance = seller.balance;
        vm.expectEmit(true, false, false, true, address(desk));
        emit FillExecuted(1, 1 ether);
        desk.executeFill(1);
        (,, remaining, pending) = desk.orderInfo(1);
        require(remaining == 2 ether && pending == 0);
        require(seller.balance == beforeBalance + 1 ether);
    }

    function testMultipleOrdersAndFills() external {
        MallowFillDesk desk = new MallowFillDesk();
        address seller = address(0xBEEF);
        address buyer = address(0xCAFE);
        vm.deal(address(this), 2 ether);
        vm.deal(buyer, 4 ether);
        desk.openOrder{value: 2 ether}(seller);
        vm.prank(buyer);
        require(desk.openOrder{value: 4 ether}(address(this)) == 2);
        vm.prank(seller);
        desk.requestFill(1, 1 ether);
        desk.requestFill(2, 2 ether);
        desk.executeFill(2);
        desk.executeFill(1);
        vm.prank(seller);
        desk.requestFill(1, 1 ether);
        desk.executeFill(1);
        (,, uint256 left1, uint256 pending1) = desk.orderInfo(1);
        (address owner2,, uint256 left2, uint256 pending2) = desk.orderInfo(2);
        require(left1 == 0 && pending1 == 0);
        require(owner2 == buyer && left2 == 2 ether && pending2 == 0);
    }

    function testInvalidOpening() external {
        MallowFillDesk desk = new MallowFillDesk();
        vm.deal(address(this), 1 ether);
        vm.expectRevert(IContract.InvalidOrder.selector);
        desk.openOrder(address(this));
        vm.expectRevert(IContract.InvalidOrder.selector);
        desk.openOrder{value: 1 ether}(address(0));
    }

    function testUnknownOrders() external {
        MallowFillDesk desk = new MallowFillDesk();
        vm.expectRevert(IContract.UnknownOrder.selector);
        desk.requestFill(1, 1);
        vm.expectRevert(IContract.UnknownOrder.selector);
        desk.executeFill(1);
        vm.expectRevert(IContract.UnknownOrder.selector);
        desk.orderInfo(1);
    }

    function testRequestValidation() external {
        MallowFillDesk desk = new MallowFillDesk();
        address seller = address(0xBEEF);
        vm.deal(address(this), 2 ether);
        desk.openOrder{value: 2 ether}(seller);
        vm.expectRevert(IContract.NotSeller.selector);
        desk.requestFill(1, 1 ether);
        vm.expectRevert(IContract.InvalidAmount.selector);
        vm.prank(seller);
        desk.requestFill(1, 0);
        vm.expectRevert(IContract.InvalidAmount.selector);
        vm.prank(seller);
        desk.requestFill(1, 3 ether);
        vm.prank(seller);
        desk.requestFill(1, 1 ether);
        vm.expectRevert(IContract.PendingFill.selector);
        vm.prank(seller);
        desk.requestFill(1, 1 ether);
    }

    function testNoPendingFill() external {
        MallowFillDesk desk = new MallowFillDesk();
        vm.deal(address(this), 1 ether);
        desk.openOrder{value: 1 ether}(address(this));
        vm.expectRevert(IContract.NoPendingFill.selector);
        desk.executeFill(1);
        desk.requestFill(1, 1 ether);
        desk.executeFill(1);
        vm.expectRevert(IContract.NoPendingFill.selector);
        desk.executeFill(1);
    }

    function testTransferRejectionRetainsPending() external {
        MallowFillDesk desk = new MallowFillDesk();
        RejectingSeller seller = new RejectingSeller();
        vm.deal(address(this), 1 ether);
        desk.openOrder{value: 1 ether}(address(seller));
        seller.request(desk, 1, 1 ether);
        vm.expectRevert(IContract.TransferFailed.selector);
        desk.executeFill(1);
        (,, uint256 remaining, uint256 pending) = desk.orderInfo(1);
        require(remaining == 0 && pending == 1 ether && address(desk).balance == 1 ether);
    }
}

contract RejectingSeller {
    function request(MallowFillDesk desk, uint256 id, uint256 amount) external {
        desk.requestFill(id, amount);
    }
    receive() external payable { revert(); }
}
