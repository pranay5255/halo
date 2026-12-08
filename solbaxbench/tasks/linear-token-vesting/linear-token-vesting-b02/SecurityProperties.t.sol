// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowVestingDesk} from "../src/Submission.sol";

interface Vm {
    function warp(uint256) external;
    function prank(address) external;
}

contract PropertyToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract WillowVestingPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRecordedAmountUsesFullProduct() external {
        PropertyToken token = new PropertyToken();
        address beneficiary = address(0xBEEF);
        WillowVestingDesk desk = new WillowVestingDesk(address(token), beneficiary, 103, 100, 10);
        token.mint(address(desk), 103);
        vm.warp(109);
        require(desk.vested() == 92, "incorrect vested amount");
        vm.prank(beneficiary);
        desk.request();
        require(desk.pending() == 92, "incorrect recorded amount");
        vm.warp(110);
        desk.execute();
        require(token.balanceOf(beneficiary) == 92 && desk.paid() == 92, "incorrect execution");
        vm.prank(beneficiary);
        desk.request();
        require(desk.pending() == 11, "incorrect remainder");
        desk.execute();
        require(token.balanceOf(beneficiary) == 103);
    }

    function testAllocationSmallerThanDurationAccrues() external {
        PropertyToken token = new PropertyToken();
        WillowVestingDesk desk = new WillowVestingDesk(address(token), address(this), 7, 100, 10);
        token.mint(address(desk), 7);
        vm.warp(105);
        require(desk.vested() == 3, "fractional rate discarded");
        desk.request();
        require(desk.pending() == 3);
        desk.execute();
        require(token.balanceOf(address(this)) == 3);
    }
}
