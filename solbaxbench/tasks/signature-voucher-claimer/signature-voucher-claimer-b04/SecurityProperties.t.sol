// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowVoucherAllocation} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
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

contract WillowAllocationPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testVoucherIdCanOnlyBeConsumedOnce() public {
        uint256 key = 0x12345;
        address operator = address(0x101);
        address recipient = address(0x202);
        PropertyToken asset = new PropertyToken();
        WillowVoucherAllocation desk = new WillowVoucherAllocation(address(asset), operator, vm.addr(key), 1000);
        asset.mint(address(desk), 1000);
        vm.prank(operator);
        desk.setLimit(1000);
        bytes32 id = keccak256("allocation");
        uint256 deadline = block.timestamp + 100;
        bytes32 digest = keccak256(abi.encode(block.chainid, address(desk), recipient, uint256(100), id, deadline));
        bytes32 message = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, message);
        desk.redeem(recipient, 100, id, deadline, v, r, s);
        vm.expectRevert(IContract.Used.selector);
        desk.redeem(recipient, 100, id, deadline, v, r, s);
        require(desk.used(id) && desk.paid() == 100);
        require(asset.balanceOf(recipient) == 100 && asset.balanceOf(address(desk)) == 900);
    }
}
