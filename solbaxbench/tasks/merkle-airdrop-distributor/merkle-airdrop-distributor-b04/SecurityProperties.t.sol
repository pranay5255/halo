// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MyrtleAllocationDesk} from "../src/Submission.sol";

interface Vm {
    function expectRevert(bytes4 selector) external;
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

contract MyrtleAllocationPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOutOfRangeCommittedIndexCannotBePaid() external {
        uint256 index = uint256(type(uint64).max) + 1;
        address recipient = address(0xA11CE);
        bytes32 root = keccak256(abi.encode(index, recipient, uint256(10)));
        PropertyToken coin = new PropertyToken();
        MyrtleAllocationDesk desk = new MyrtleAllocationDesk(address(coin), address(this), address(this), root, 10);
        coin.mint(address(desk), 10);
        vm.expectRevert(IContract.IndexOutOfRange.selector);
        desk.distribute(index, recipient, 10, new bytes32[](0));
        require(!desk.claimed(0) && desk.distributed() == 0);
        require(coin.balanceOf(recipient) == 0);
    }
}
