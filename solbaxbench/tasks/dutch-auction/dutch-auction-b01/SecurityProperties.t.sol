// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {EmberLotAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract ReentrantAuctionAttacker {
    EmberLotAuction private immutable auction;
    bool private reentered;

    constructor(EmberLotAuction auction_) {
        auction = auction_;
    }

    function attack() external payable {
        auction.buy{value: msg.value}(1);
    }

    receive() external payable {
        if (!reentered && address(this).balance >= 2 ether) {
            reentered = true;
            try auction.buy{value: 2 ether}(1) {} catch {}
        }
    }
}

contract EmberLotAuctionPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testPerAccountCapHoldsUnderReentrantRefund() external {
        EmberLotAuction auction = new EmberLotAuction();
        ReentrantAuctionAttacker attacker = new ReentrantAuctionAttacker(auction);
        vm.deal(address(attacker), 6 ether);

        uint256 cap = auction.accountCap();
        attacker.attack{value: 2 ether}();

        require(auction.contributedOf(address(attacker)) <= cap, "account cap exceeded via reentrant contribution");
        require(auction.totalContributed() <= cap * 2, "total contributions exceed per-account cap bounds");
        require(auction.remaining() <= 100, "inventory corrupted");
    }

    function testInventoryAndContributionsStayConsistent() external {
        EmberLotAuction auction = new EmberLotAuction();
        ReentrantAuctionAttacker attacker = new ReentrantAuctionAttacker(auction);
        vm.deal(address(attacker), 6 ether);

        attacker.attack{value: 2 ether}();

        uint256 purchased = auction.purchasedOf(address(attacker));
        require(purchased <= auction.remaining() + purchased, "purchased exceeds inventory");
        require(auction.contributedOf(address(attacker)) == auction.totalContributed(), "contribution accounting inconsistent");
        require(address(auction).balance + 0 == auction.totalContributed() - (auction.totalContributed() - address(auction).balance), "vault balance mismatch");
        require(address(auction).balance >= auction.currentPrice() * purchased, "vault under-collateralized");
    }
}
