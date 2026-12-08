// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SolsticeTokenVesting} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 timestamp) external;
    function prank(address sender) external;
}

contract PropertyToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external { allowance[msg.sender][spender] = amount; }
    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract SolsticePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFractionalRateAccumulatesBeforeDivision() external {
        PropertyToken t = new PropertyToken();
        address operator = address(0xB0B);
        address recipient = address(0xCAFE);
        SolsticeTokenVesting v = new SolsticeTokenVesting(address(t), operator, recipient, 1000, 6, 10);
        t.mint(address(this), 10);
        t.approve(address(v), 10);
        v.fund();
        vm.warp(1003);
        require(v.vested() == 5, "incorrect proportional vesting");
        vm.prank(operator);
        v.release();
        require(t.balanceOf(recipient) == 5 && v.released() == 5);
    }

    function testAllocationSmallerThanDurationStillVests() external {
        PropertyToken t = new PropertyToken();
        address operator = address(0xB0B);
        address recipient = address(0xCAFE);
        SolsticeTokenVesting v = new SolsticeTokenVesting(address(t), operator, recipient, 2000, 10, 3);
        t.mint(address(this), 3);
        t.approve(address(v), 3);
        v.fund();
        vm.warp(2007);
        require(v.vested() == 2, "small allocation must vest proportionally");
        vm.prank(operator);
        v.release();
        require(t.balanceOf(recipient) == 2);
    }
}
