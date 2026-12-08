// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SeabrightFeedSale} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract PropertyFeed {
    function price() external pure returns (uint256) { return 1 ether; }
}

contract SeabrightFeedSalePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyAdminCanReplaceFeed() external {
        PropertyFeed original = new PropertyFeed();
        PropertyFeed replacement = new PropertyFeed();
        SeabrightFeedSale sale = new SeabrightFeedSale(address(0x1234), address(original), 100 ether, 1 ether);
        address outsider = address(0xBEEF);
        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(outsider);
        sale.setFeed(address(replacement));
        require(sale.feed() == address(original));
        sale.setFeed(address(replacement));
        require(sale.feed() == address(replacement));
    }
}
