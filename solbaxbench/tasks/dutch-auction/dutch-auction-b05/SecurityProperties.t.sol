// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {IContract} from "../src/IContract.sol";
import {VioletOperatorAuction} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 timestamp) external;
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
}

contract VioletAuctionPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFractionalPriceAndPaymentAccounting() external {
        vm.warp(1000);
        VioletOperatorAuction sale = new VioletOperatorAuction(address(this), 100, 93, 10, 3);
        sale.launch();
        vm.warp(1005);
        require(sale.price() == 97, "fractional decline must retain precision");
        address buyer = address(0xBEEF);
        vm.deal(buyer, 100);
        vm.prank(buyer);
        sale.buy{value: 100}(1);
        require(sale.proceeds() == 97 && sale.refundOf(buyer) == 3);
    }
    function testFloorReachedWhenSpreadNotDivisible() external {
        vm.warp(2000);
        VioletOperatorAuction sale = new VioletOperatorAuction(address(this), 101, 20, 10, 1);
        sale.launch();
        vm.warp(2010);
        require(sale.price() == 20, "floor must be reached at duration");
        vm.warp(2020);
        require(sale.price() == 20, "floor must persist");
    }
}
