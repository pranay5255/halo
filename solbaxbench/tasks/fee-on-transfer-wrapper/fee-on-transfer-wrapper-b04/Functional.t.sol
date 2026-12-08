// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MarshOperatorWrapper} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract FunctionalFeeToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        _move(msg.sender, to, amount);
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        _move(from, to, amount);
        return true;
    }
    function _move(address from, address to, uint256 amount) private {
        balanceOf[from] -= amount;
        balanceOf[to] += amount - amount / 10;
    }
}

contract MarshWrapperFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0x1234);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    event OperatorChanged(address indexed previousOperator, address indexed newOperator);
    event Wrapped(address indexed operator, address indexed account, uint256 requested, uint256 credited);
    event Redeemed(address indexed account, uint256 amount);

    function _setup() private returns (FunctionalFeeToken t, MarshOperatorWrapper w) {
        t = new FunctionalFeeToken();
        w = new MarshOperatorWrapper(address(t), OP);
        t.mint(OP, 1000);
        vm.prank(OP);
        t.approve(address(w), 1000);
    }

    function testInitialRolesAndViews() external {
        (FunctionalFeeToken t, MarshOperatorWrapper w) = _setup();
        require(w.token() == address(t));
        require(w.admin() == address(this));
        require(w.operator() == OP);
        require(w.totalUnits() == 0 && w.unitsOf(ALICE) == 0);
    }

    function testWrapCreditsActualReceiptAndEmits() external {
        (FunctionalFeeToken t, MarshOperatorWrapper w) = _setup();
        vm.expectEmit(true, true, false, true, address(w));
        emit Wrapped(OP, ALICE, 100, 90);
        vm.prank(OP);
        w.wrapFor(ALICE, 100);
        require(w.unitsOf(ALICE) == 90 && w.totalUnits() == 90);
        require(t.balanceOf(address(w)) == 90);
    }

    function testMultipleHoldersAndRedeem() external {
        (FunctionalFeeToken t, MarshOperatorWrapper w) = _setup();
        vm.prank(OP);
        w.wrapFor(ALICE, 100);
        vm.prank(OP);
        w.wrapFor(BOB, 200);
        vm.expectEmit(true, false, false, true, address(w));
        emit Redeemed(ALICE, 50);
        vm.prank(ALICE);
        w.redeem(50);
        require(w.unitsOf(ALICE) == 40 && w.unitsOf(BOB) == 180);
        require(w.totalUnits() == 220 && t.balanceOf(ALICE) == 45);
        require(t.balanceOf(address(w)) == 220);
    }

    function testAdminChangesOperator() external {
        (FunctionalFeeToken t, MarshOperatorWrapper w) = _setup();
        vm.expectEmit(true, true, false, true, address(w));
        emit OperatorChanged(OP, BOB);
        w.setOperator(BOB);
        require(w.operator() == BOB);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OP);
        w.wrapFor(ALICE, 10);
        t.mint(BOB, 100);
        vm.prank(BOB);
        t.approve(address(w), 100);
        vm.prank(BOB);
        w.wrapFor(ALICE, 100);
        require(w.unitsOf(ALICE) == 90);
    }

    function testUnauthorizedRoleCalls() external {
        (, MarshOperatorWrapper w) = _setup();
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OP);
        w.setOperator(BOB);
        vm.expectRevert(IContract.Unauthorized.selector);
        w.wrapFor(ALICE, 10);
    }

    function testZeroArguments() external {
        (, MarshOperatorWrapper w) = _setup();
        vm.expectRevert(IContract.ZeroAddress.selector);
        w.setOperator(address(0));
        vm.expectRevert(IContract.ZeroAddress.selector);
        vm.prank(OP);
        w.wrapFor(address(0), 10);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(OP);
        w.wrapFor(ALICE, 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        w.redeem(0);
    }

    function testInsufficientUnits() external {
        (, MarshOperatorWrapper w) = _setup();
        vm.prank(OP);
        w.wrapFor(ALICE, 100);
        vm.expectRevert(IContract.InsufficientUnits.selector);
        vm.prank(ALICE);
        w.redeem(91);
        require(w.unitsOf(ALICE) == 90 && w.totalUnits() == 90);
    }

    function testConstructorRejectsZeroAddress() external {
        FunctionalFeeToken t = new FunctionalFeeToken();
        vm.expectRevert(IContract.ZeroAddress.selector);
        new MarshOperatorWrapper(address(0), OP);
        vm.expectRevert(IContract.ZeroAddress.selector);
        new MarshOperatorWrapper(address(t), address(0));
    }

    function testDirectTransferCreatesNoUnits() external {
        (FunctionalFeeToken t, MarshOperatorWrapper w) = _setup();
        vm.prank(OP);
        t.transfer(address(w), 100);
        require(t.balanceOf(address(w)) == 90);
        require(w.totalUnits() == 0 && w.unitsOf(OP) == 0);
    }
}
