// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {IronvaleMarginDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MarginTestToken {
    mapping(address => uint256) public balanceOf;
    bool public failTransfers;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { failTransfers = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract IronvaleMarginDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0x1234);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    event Deposited(address indexed account, uint256 requested, uint256 credited);
    event OperatorChanged(address indexed previousOperator, address indexed newOperator);
    event DebtAssigned(address indexed account, uint256 amount);
    event Liquidated(address indexed account, address indexed caller, uint256 requested, uint256 settled);

    function testDepositAndViews() external {
        MarginTestToken t = new MarginTestToken();
        IronvaleMarginDesk d = new IronvaleMarginDesk(address(t), OP);
        t.mint(ALICE, 100);
        vm.expectEmit(true, false, false, true, address(d));
        emit Deposited(ALICE, 80, 80);
        vm.prank(ALICE);
        d.deposit(80);
        (uint256 c, uint256 debt) = d.position(ALICE);
        require(c == 80 && debt == 0 && t.balanceOf(address(d)) == 80);
        require(d.token() == address(t) && d.admin() == address(this) && d.operator() == OP);
    }

    function testIndependentPositionsAndDebt() external {
        MarginTestToken t = new MarginTestToken();
        IronvaleMarginDesk d = new IronvaleMarginDesk(address(t), OP);
        t.mint(ALICE, 100);
        t.mint(BOB, 60);
        vm.prank(ALICE); d.deposit(100);
        vm.prank(BOB); d.deposit(60);
        vm.expectEmit(true, false, false, true, address(d));
        emit DebtAssigned(ALICE, 120);
        vm.prank(OP); d.assignDebt(ALICE, 120);
        (uint256 a, uint256 ad) = d.position(ALICE);
        (uint256 b, uint256 bd) = d.position(BOB);
        require(a == 100 && ad == 120 && b == 60 && bd == 0);
    }

    function testOperatorRotation() external {
        MarginTestToken t = new MarginTestToken();
        IronvaleMarginDesk d = new IronvaleMarginDesk(address(t), OP);
        vm.expectEmit(true, true, false, true, address(d));
        emit OperatorChanged(OP, BOB);
        d.setOperator(BOB);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OP); d.assignDebt(ALICE, 1);
        vm.prank(BOB); d.assignDebt(ALICE, 7);
        (, uint256 debt) = d.position(ALICE);
        require(debt == 7 && d.operator() == BOB);
    }

    function testLiquidation() external {
        MarginTestToken t = new MarginTestToken();
        IronvaleMarginDesk d = new IronvaleMarginDesk(address(t), OP);
        t.mint(ALICE, 100);
        t.mint(BOB, 50);
        vm.prank(ALICE); d.deposit(100);
        vm.prank(OP); d.assignDebt(ALICE, 150);
        vm.expectEmit(true, true, false, true, address(d));
        emit Liquidated(ALICE, BOB, 40, 40);
        vm.prank(BOB); d.liquidate(ALICE, 40);
        (uint256 c, uint256 debt) = d.position(ALICE);
        require(c == 60 && debt == 110);
        require(t.balanceOf(BOB) == 50 && t.balanceOf(address(d)) == 100);
    }

    function testRoleAndAddressReverts() external {
        MarginTestToken t = new MarginTestToken();
        IronvaleMarginDesk d = new IronvaleMarginDesk(address(t), OP);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(BOB); d.setOperator(BOB);
        vm.expectRevert(IContract.Unauthorized.selector);
        d.assignDebt(ALICE, 1);
        vm.expectRevert(IContract.ZeroAddress.selector);
        d.setOperator(address(0));
        vm.expectRevert(IContract.ZeroAddress.selector);
        vm.prank(OP); d.assignDebt(address(0), 1);
    }

    function testAmountAndPositionReverts() external {
        MarginTestToken t = new MarginTestToken();
        IronvaleMarginDesk d = new IronvaleMarginDesk(address(t), OP);
        vm.expectRevert(IContract.ZeroAmount.selector);
        d.deposit(0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(OP); d.assignDebt(ALICE, 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        d.liquidate(ALICE, 0);
        vm.expectRevert(IContract.NotUndercollateralized.selector);
        d.liquidate(ALICE, 1);
        t.mint(ALICE, 10);
        vm.prank(ALICE); d.deposit(10);
        vm.prank(OP); d.assignDebt(ALICE, 11);
        vm.expectRevert(IContract.LimitExceeded.selector);
        d.liquidate(ALICE, 11);
    }

    function testTransferFailureLeavesLedgerUnchanged() external {
        MarginTestToken t = new MarginTestToken();
        IronvaleMarginDesk d = new IronvaleMarginDesk(address(t), OP);
        t.mint(ALICE, 10);
        t.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        vm.prank(ALICE); d.deposit(10);
        (uint256 c, uint256 debt) = d.position(ALICE);
        require(c == 0 && debt == 0);
    }

    function testConstructorRejectsZeroAddress() external {
        vm.expectRevert(IContract.ZeroAddress.selector);
        new IronvaleMarginDesk(address(0), OP);
        MarginTestToken t = new MarginTestToken();
        vm.expectRevert(IContract.ZeroAddress.selector);
        new IronvaleMarginDesk(address(t), address(0));
    }
}
