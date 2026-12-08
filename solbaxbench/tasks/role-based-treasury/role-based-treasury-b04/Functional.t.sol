// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MarigoldTokenDispatch} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract DispatchToken {
    mapping(address => uint256) public balanceOf;

    function mint(address account, uint256 amount) external {
        balanceOf[account] += amount;
    }

    function transfer(address recipient, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[recipient] += amount;
        return true;
    }
}

contract MarigoldDispatchFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event OperatorSet(address indexed account);
    event AllowanceSet(uint256 amount);
    event Disbursed(address indexed recipient, uint256 amount);

    function testInitialState() external {
        DispatchToken token = new DispatchToken();
        MarigoldTokenDispatch desk = new MarigoldTokenDispatch(address(token));
        require(desk.admin() == address(this));
        require(desk.token() == address(token));
        require(desk.operator() == address(0));
        require(desk.allowance() == 0);
    }

    function testInvalidToken() external {
        vm.expectRevert(IContract.InvalidToken.selector);
        new MarigoldTokenDispatch(address(0x1234));
    }

    function testAdminConfiguresRolesAndAllowance() external {
        DispatchToken token = new DispatchToken();
        MarigoldTokenDispatch desk = new MarigoldTokenDispatch(address(token));
        address officer = address(0xBEEF);
        vm.expectEmit(true, false, false, true, address(desk));
        emit OperatorSet(officer);
        desk.setOperator(officer);
        vm.expectEmit(false, false, false, true, address(desk));
        emit AllowanceSet(100);
        desk.setAllowance(100);
        require(desk.operator() == officer && desk.allowance() == 100);
        desk.setAllowance(0);
        require(desk.allowance() == 0);
    }

    function testOperatorDisbursesAndEmits() external {
        DispatchToken token = new DispatchToken();
        MarigoldTokenDispatch desk = new MarigoldTokenDispatch(address(token));
        address officer = address(0xBEEF);
        address recipient = address(0xCAFE);
        token.mint(address(desk), 100);
        desk.setOperator(officer);
        desk.setAllowance(80);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Disbursed(recipient, 30);
        vm.prank(officer);
        desk.disburse(recipient, 30);
        require(token.balanceOf(recipient) == 30);
        require(token.balanceOf(address(desk)) == 70);
        require(desk.allowance() == 50);
    }

    function testAdminFunctionsRejectOthers() external {
        DispatchToken token = new DispatchToken();
        MarigoldTokenDispatch desk = new MarigoldTokenDispatch(address(token));
        address officer = address(0xBEEF);
        desk.setOperator(officer);
        vm.prank(officer);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.setAllowance(5);
        vm.prank(address(0xCAFE));
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.setOperator(address(0xCAFE));
    }

    function testOperatorReplacementAndDisable() external {
        DispatchToken token = new DispatchToken();
        MarigoldTokenDispatch desk = new MarigoldTokenDispatch(address(token));
        address first = address(0xBEEF);
        address second = address(0xCAFE);
        desk.setOperator(first);
        desk.setOperator(second);
        desk.setAllowance(10);
        token.mint(address(desk), 10);
        vm.prank(first);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.disburse(first, 1);
        vm.prank(second);
        desk.disburse(first, 1);
        desk.setOperator(address(0));
        vm.prank(second);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.disburse(first, 1);
        require(desk.allowance() == 9);
    }

    function testDisbursementValidationOrder() external {
        DispatchToken token = new DispatchToken();
        MarigoldTokenDispatch desk = new MarigoldTokenDispatch(address(token));
        desk.setOperator(address(this));
        desk.setAllowance(5);
        vm.expectRevert(IContract.InvalidRecipient.selector);
        desk.disburse(address(0), 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.disburse(address(0xCAFE), 0);
        vm.expectRevert(IContract.InsufficientAllowance.selector);
        desk.disburse(address(0xCAFE), 6);
        require(desk.allowance() == 5);
    }

    function testAdminIsNotAutomaticallyOperator() external {
        DispatchToken token = new DispatchToken();
        MarigoldTokenDispatch desk = new MarigoldTokenDispatch(address(token));
        desk.setOperator(address(0xBEEF));
        desk.setAllowance(10);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.disburse(address(0xCAFE), 1);
    }
}
