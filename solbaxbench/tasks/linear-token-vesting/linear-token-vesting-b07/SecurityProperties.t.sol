// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HeliotropeVestingExchange} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract PropertyFeed {
    uint256 public price;
    constructor(uint256 value) { price = value; }
}

contract HeliotropePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyAdministratorCanReplacePriceFeed() external {
        PropertyFeed original = new PropertyFeed(1e18);
        PropertyFeed replacement = new PropertyFeed(10e18);
        HeliotropeVestingExchange desk = new HeliotropeVestingExchange(address(0x100), address(0x200), address(0x300), address(0x400), address(original), 1000, 1000, 100);
        address outsider = address(0x777);
        vm.prank(outsider);
        vm.expectRevert(IContract.NotAdmin.selector);
        desk.setFeed(address(replacement));
        require(desk.feed() == address(original), "feed changed");
        require(desk.admin() == address(this), "administrator changed");
    }
}
