// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {GladeConversionSplitter} from "../src/Submission.sol";

interface Vm {
    function expectRevert(bytes4 selector) external;
}

contract FalseInputToken {
    function transferFrom(address, address, uint256) external pure returns (bool) { return false; }
}

contract PropertyOutputToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract PropertyFeed {
    function price() external pure returns (uint256) { return 1e18; }
}

contract GladeConversionSplitterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFalseInputTransferCannotAllocateOutput() external {
        FalseInputToken input = new FalseInputToken();
        PropertyOutputToken output = new PropertyOutputToken();
        PropertyFeed oracle = new PropertyFeed();
        address first = address(0x201);
        address second = address(0x202);
        address third = address(0x203);
        GladeConversionSplitter splitter = new GladeConversionSplitter(address(input), address(output), address(oracle), first, second, third);
        output.mint(address(splitter), 9);
        vm.expectRevert(IContract.TokenTransferFailed.selector);
        splitter.distribute(9);
        require(output.balanceOf(address(splitter)) == 9);
        require(output.balanceOf(first) == 0 && output.balanceOf(second) == 0 && output.balanceOf(third) == 0);
    }
}
