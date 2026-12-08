// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowcrestVestingDesk} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 timestamp) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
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

contract WillowcrestPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyBeneficiaryCanChoosePayout() external {
        vm.warp(1000);
        PropertyToken token = new PropertyToken();
        address beneficiary = address(0xBEEF);
        address outsider = address(0xBAD);
        WillowcrestVestingDesk desk = new WillowcrestVestingDesk(address(token), beneficiary, 1000, 1000, 1100);
        token.mint(address(desk), 1000);
        vm.warp(1100);
        vm.prank(outsider);
        vm.expectRevert(IContract.NotBeneficiary.selector);
        desk.request(outsider, 1000);
        (address destination, uint256 amount) = desk.pending();
        require(destination == address(0) && amount == 0);
        require(desk.released() == 0 && token.balanceOf(address(desk)) == 1000);
    }
}
