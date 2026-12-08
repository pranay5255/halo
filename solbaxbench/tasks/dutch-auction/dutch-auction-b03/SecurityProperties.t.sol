// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SableTierAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function warp(uint256 newTimestamp) external;
}

contract SableTierAuctionPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testQuoteUsesFullPrecisionArithmeticForLargeVolumes() external {
        SableTierAuction auction = new SableTierAuction();
        vm.deal(address(this), 200 ether);

        uint256 quantity = 100;
        (uint256 unitPrice, uint256 baseCost, uint256 fee, uint256 totalDue) = auction.quote(address(this), quantity);

        require(unitPrice == 1 ether, "unexpected unit price");
        require(baseCost == unitPrice * quantity, "base cost not equal to full-precision product");
        require(fee == (baseCost * 500) / 10000, "fee not derived from full-precision base cost");
        require(totalDue == baseCost + fee, "total due mismatch");

        auction.buy{value: totalDue}(quantity);
        require(address(auction).balance == totalDue, "auction retained a truncated amount");
        require(auction.remainingInventory() == 1000 - quantity, "inventory not debited correctly");
        require(auction.cumulativeBought(address(this)) == quantity, "cumulative volume not credited");
    }

    function testFloorPriceLargePurchaseAlsoUsesFullPrecision() external {
        SableTierAuction auction = new SableTierAuction();
        vm.deal(address(this), 200 ether);
        vm.warp(block.timestamp + 1 days);

        uint256 quantity = 500;
        (uint256 unitPrice, uint256 baseCost, uint256 fee, uint256 totalDue) = auction.quote(address(this), quantity);

        require(unitPrice == 0.1 ether, "price did not reach floor");
        require(baseCost == 0.1 ether * quantity, "floor base cost not full precision");
        require(totalDue == baseCost + fee, "floor total due mismatch");

        auction.buy{value: totalDue}(quantity);
        require(address(auction).balance == totalDue, "floor purchase retained wrong amount");
        require(auction.remainingInventory() == 500, "inventory mismatch after floor purchase");
    }
}
