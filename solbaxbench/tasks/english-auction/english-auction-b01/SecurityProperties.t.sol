// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {GaleHarborBidStair} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RogueSeller {
    GaleHarborBidStair private auction;
    bool private reentered;

    function setAuction(GaleHarborBidStair auction_) external {
        auction = auction_;
    }

    function runSettle() external {
        auction.settle();
    }

    receive() external payable {
        if (!reentered) {
            reentered = true;
            try auction.settle() {} catch {}
        }
    }
}

contract GaleHarborBidStairPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant CAROL = address(0xCA01);

    function testSettlementPayoutIsBoundedByWinningBidAndVaultStaysSolvent() external {
        RogueSeller seller = new RogueSeller();
        GaleHarborBidStair auction = new GaleHarborBidStair(address(seller));
        seller.setAuction(auction);

        vm.deal(ALICE, 5 ether);
        vm.deal(BOB, 5 ether);
        vm.deal(CAROL, 5 ether);
        vm.prank(ALICE);
        auction.bid{value: 1 ether}();
        vm.prank(BOB);
        auction.bid{value: 2 ether}();
        vm.prank(CAROL);
        auction.bid{value: 3 ether}();

        uint256 vaultBefore = address(auction).balance;
        seller.runSettle();

        require(auction.isSettled(), "auction not settled");
        require(address(seller).balance <= auction.highestBid(), "seller paid more than the winning bid");
        uint256 outstanding = auction.contributedOf(ALICE) + auction.contributedOf(BOB) + auction.contributedOf(CAROL);
        require(address(auction).balance >= outstanding, "vault cannot cover recorded contributions");
        require(address(auction).balance <= vaultBefore, "vault paid out more than it held");
    }
}
