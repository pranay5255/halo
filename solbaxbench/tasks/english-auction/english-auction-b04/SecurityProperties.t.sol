// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {NorthlightTimelockAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract RogueSeller {
    NorthlightTimelockAuction private immutable auction;
    bool private reentered;

    constructor(NorthlightTimelockAuction auction_) {
        auction = auction_;
    }

    function init() external {
        auction.initialize();
    }

    function fund() external payable {
        auction.fund{value: msg.value}();
    }

    function start(uint256 duration) external {
        auction.startAuction(duration);
    }

    function request() external {
        auction.requestSettlement();
    }

    function execute() external {
        auction.executeSettlement();
    }

    receive() external payable {
        if (!reentered) {
            reentered = true;
            try auction.executeSettlement() {} catch {}
        }
    }
}

contract NorthlightTimelockAuctionPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testSettlementPaysWinningBidExactlyOnce() external {
        NorthlightTimelockAuction auction = new NorthlightTimelockAuction();
        RogueSeller rogue = new RogueSeller(auction);
        rogue.init();
        vm.deal(address(rogue), 10 ether);
        rogue.fund{value: 10 ether}();
        rogue.start(100);

        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 2 ether);
        vm.deal(bob, 3 ether);
        vm.prank(alice);
        auction.bid{value: 1 ether}();
        vm.prank(bob);
        auction.bid{value: 2 ether}();
        require(auction.highestBid() == 2 ether);

        vm.warp(block.timestamp + 100);
        rogue.request();
        vm.warp(block.timestamp + auction.settlementDelay());

        uint256 before = address(rogue).balance;
        rogue.execute();
        uint256 gained = address(rogue).balance - before;

        require(auction.isSettled(), "not settled");
        require(!auction.isActive(), "still active");
        require(gained == 2 ether, "winning bid paid more than once");
        require(address(auction).balance == 10 ether, "auction drained beyond winning bid");
    }
}
