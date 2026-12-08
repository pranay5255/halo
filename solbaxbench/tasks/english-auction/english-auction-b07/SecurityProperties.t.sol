// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {HarborMilestoneAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract MilestoneSellerAttacker {
    HarborMilestoneAuction private immutable auction;
    uint256 private depth;

    constructor(HarborMilestoneAuction auction_) {
        auction = auction_;
    }

    function start(uint256 startingBid, uint256 duration) external {
        auction.startAuction(startingBid, duration);
    }

    function recordMilestone() external {
        auction.recordMilestone();
    }

    function releaseProceeds() external {
        auction.releaseProceeds();
    }

    receive() external payable {
        if (depth == 0) {
            depth = 1;
            try auction.releaseProceeds() {} catch {}
        }
    }
}

contract HarborMilestoneAuctionPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testReleaseProceedsCannotConsumeRefundReserves() external {
        HarborMilestoneAuction auction = new HarborMilestoneAuction();
        MilestoneSellerAttacker seller = new MilestoneSellerAttacker(auction);
        seller.start(1 ether, 1 days);

        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        address carol = address(0xCA401);
        vm.deal(alice, 2 ether);
        vm.deal(bob, 3 ether);
        vm.deal(carol, 4 ether);

        vm.prank(alice);
        auction.bid{value: 1 ether}();
        vm.prank(bob);
        auction.bid{value: 2 ether}();
        vm.prank(carol);
        auction.bid{value: 3 ether}();

        require(auction.pendingReturns(alice) == 1 ether);
        require(auction.pendingReturns(bob) == 2 ether);

        vm.warp(block.timestamp + 1 days + 1);
        auction.settleAuction();

        seller.recordMilestone();
        seller.releaseProceeds();

        uint256 reserved = auction.pendingReturns(alice) + auction.pendingReturns(bob);
        require(address(auction).balance >= reserved, "refund reserves consumed");
    }
}
