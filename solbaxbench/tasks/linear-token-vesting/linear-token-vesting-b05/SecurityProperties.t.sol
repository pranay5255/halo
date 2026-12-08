// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SeabirdVestingDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function warp(uint256 timestamp) external;
}

contract PropertyToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract SeabirdVestingPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyAdminCanAssignOrReplaceOperator() external {
        PropertyToken coin = new PropertyToken();
        SeabirdVestingDesk desk = new SeabirdVestingDesk(address(coin), address(0xBEEF), 1000, 1000, 100);
        address operator = address(0x1234);
        address outsider = address(0x9876);
        desk.setOperator(operator);
        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(outsider);
        desk.setOperator(outsider);
        require(desk.operator() == operator);
        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(operator);
        desk.setOperator(address(0));
        require(desk.operator() == operator);
    }

    function testNonOperatorCannotReleaseEvenWhenVested() external {
        PropertyToken coin = new PropertyToken();
        SeabirdVestingDesk desk = new SeabirdVestingDesk(address(coin), address(0xBEEF), 1000, 1000, 100);
        coin.mint(address(desk), 1000);
        desk.setOperator(address(0x1234));
        vm.warp(1050);
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(address(0x9876));
        desk.release();
        require(desk.released() == 0 && coin.balanceOf(address(desk)) == 1000);
    }
}
