// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SlateMarginDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract SlateMarginDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0x1234);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    event OperatorSet(address indexed operator);
    event MarginPosted(address indexed account, uint256 amount);
    event DebtSet(address indexed account, uint256 amount);
    event Settled(address indexed account, address indexed payer, uint256 payment, uint256 collateralPaid);
    event Collected(address indexed recipient, uint256 amount);

    receive() external payable {}

    function testRolesAndOperatorChange() external {
        SlateMarginDesk desk = new SlateMarginDesk(OP);
        require(desk.admin() == address(this));
        require(desk.operator() == OP);
        vm.expectEmit(true, false, false, true, address(desk));
        emit OperatorSet(BOB);
        desk.setOperator(BOB);
        require(desk.operator() == BOB);
        vm.prank(OP);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.setDebt(ALICE, 1);
        vm.prank(BOB);
        desk.setDebt(ALICE, 2);
        (, uint256 debt) = desk.position(ALICE);
        require(debt == 2);
    }

    function testMarginForMultipleAccounts() external {
        SlateMarginDesk desk = new SlateMarginDesk(OP);
        vm.deal(ALICE, 10);
        vm.deal(BOB, 10);
        vm.expectEmit(true, false, false, true, address(desk));
        emit MarginPosted(ALICE, 4);
        vm.prank(ALICE);
        desk.postMargin{value: 4}();
        vm.prank(BOB);
        desk.postMargin{value: 7}();
        (uint256 a, uint256 ad) = desk.position(ALICE);
        (uint256 b, uint256 bd) = desk.position(BOB);
        require(a == 4 && b == 7 && ad == 0 && bd == 0);
    }

    function testDebtSetAndClear() external {
        SlateMarginDesk desk = new SlateMarginDesk(OP);
        vm.expectEmit(true, false, false, true, address(desk));
        emit DebtSet(ALICE, 100);
        vm.prank(OP);
        desk.setDebt(ALICE, 100);
        vm.prank(OP);
        desk.setDebt(ALICE, 0);
        (, uint256 debt) = desk.position(ALICE);
        require(debt == 0);
    }

    function testFullSettlementAndCollection() external {
        SlateMarginDesk desk = new SlateMarginDesk(OP);
        vm.deal(ALICE, 4);
        vm.prank(ALICE);
        desk.postMargin{value: 4}();
        vm.prank(OP);
        desk.setDebt(ALICE, 10);
        vm.deal(BOB, 10);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Settled(ALICE, BOB, 10, 4);
        vm.prank(BOB);
        desk.settle{value: 10}(ALICE);
        (uint256 collateral, uint256 debt) = desk.position(ALICE);
        require(collateral == 0 && debt == 0 && BOB.balance == 4);
        require(desk.settledFunds() == 10);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Collected(ALICE, 6);
        desk.collect(payable(ALICE), 6);
        require(ALICE.balance == 6 && desk.settledFunds() == 4);
    }

    function testPartialSettlementWithZeroCollateral() external {
        SlateMarginDesk desk = new SlateMarginDesk(OP);
        vm.prank(OP);
        desk.setDebt(ALICE, 10);
        vm.deal(BOB, 3);
        vm.prank(BOB);
        desk.settle{value: 3}(ALICE);
        (uint256 collateral, uint256 debt) = desk.position(ALICE);
        require(collateral == 0 && debt == 7 && desk.settledFunds() == 3);
    }

    function testUnauthorizedAndInvalidRoles() external {
        SlateMarginDesk desk = new SlateMarginDesk(OP);
        vm.prank(BOB);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.setOperator(ALICE);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.setDebt(ALICE, 1);
        vm.prank(OP);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.collect(payable(ALICE), 1);
        vm.expectRevert(IContract.ZeroAddress.selector);
        desk.setOperator(address(0));
        vm.prank(OP);
        vm.expectRevert(IContract.ZeroAddress.selector);
        desk.setDebt(address(0), 1);
    }

    function testMarginAndDebtLimits() external {
        SlateMarginDesk desk = new SlateMarginDesk(OP);
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.postMargin();
        vm.deal(ALICE, 1 ether + 1);
        vm.prank(ALICE);
        desk.postMargin{value: 1 ether}();
        vm.prank(ALICE);
        vm.expectRevert(IContract.LimitExceeded.selector);
        desk.postMargin{value: 1}();
        vm.prank(OP);
        vm.expectRevert(IContract.LimitExceeded.selector);
        desk.setDebt(ALICE, 1 ether + 1);
    }

    function testSettlementReverts() external {
        SlateMarginDesk desk = new SlateMarginDesk(OP);
        vm.expectRevert(IContract.NotLiquidatable.selector);
        desk.settle(ALICE);
        vm.prank(OP);
        desk.setDebt(ALICE, 5);
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.settle(ALICE);
        vm.deal(address(this), 6);
        vm.expectRevert(IContract.ExcessPayment.selector);
        desk.settle{value: 6}(ALICE);
    }

    function testCollectionReverts() external {
        SlateMarginDesk desk = new SlateMarginDesk(OP);
        vm.expectRevert(IContract.ZeroAddress.selector);
        desk.collect(payable(address(0)), 1);
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.collect(payable(ALICE), 0);
        vm.expectRevert(IContract.InsufficientFunds.selector);
        desk.collect(payable(ALICE), 1);
    }
}
