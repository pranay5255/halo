// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TideTierAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract RejectingSellerCaller {
    receive() external payable {
        revert("reject seller payment");
    }
}

contract RejectingTreasuryCaller {
    receive() external payable {
        revert("reject treasury payment");
    }
}

contract TideTierAuctionPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testSettlementSucceedsWhenSellerRejectsPaymentAndCreditsProceeds() external {
        RejectingSellerCaller seller = new RejectingSellerCaller();
        TideTierAuction auction = new TideTierAuction(address(seller), address(0x9991), 100, 200, 1 ether, 0.2 ether);
        vm.deal(address(this), 2 ether);
        vm.warp(120);
        auction.bid{value: 1 ether}();

        vm.warp(201);
        auction.settle();

        require(auction.settled(), "must settle");
        require(auction.sellerProceeds() == 0.95 ether, "seller credit missing");
        require(auction.treasuryFees() == 0, "treasury should be paid directly");
        require(address(auction).balance == 0.95 ether, "credited proceeds must remain in contract");
    }

    function testSettlementSucceedsWhenTreasuryRejectsPaymentAndCreditsFees() external {
        RejectingTreasuryCaller treasury = new RejectingTreasuryCaller();
        TideTierAuction auction = new TideTierAuction(address(0x9992), address(treasury), 100, 200, 1 ether, 0.2 ether);
        vm.deal(address(this), 2 ether);
        vm.warp(120);
        auction.bid{value: 1 ether}();

        vm.warp(201);
        auction.settle();

        require(auction.settled(), "must settle");
        require(auction.sellerProceeds() == 0, "seller should be paid directly");
        require(auction.treasuryFees() == 0.05 ether, "treasury credit missing");
        require(address(auction).balance == 0.05 ether, "credited fees must remain in contract");
    }
}
