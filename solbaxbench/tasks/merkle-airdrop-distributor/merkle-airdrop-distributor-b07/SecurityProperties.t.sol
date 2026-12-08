// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WrenMerkleConversionDrop} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract PropertyFeed {
    uint256 private value;
    constructor(uint256 value_) { value = value_; }
    function quote() external view returns (uint256) { return value; }
}

contract WrenConversionPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyAdminCanChangeFeed() external {
        PropertyFeed original = new PropertyFeed(2 ether);
        PropertyFeed replacement = new PropertyFeed(100 ether);
        WrenMerkleConversionDrop drop = new WrenMerkleConversionDrop(address(0x101), address(0x102), address(original), bytes32(0));
        address outsider = address(0xBAD);
        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(outsider);
        drop.setFeed(address(replacement));
        require(drop.feed() == address(original));
        require(drop.admin() == address(this));
        drop.setFeed(address(replacement));
        require(drop.feed() == address(replacement));
    }
}
