// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TideTierAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract TideTierAuctionFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event BidPlaced(address indexed bidder, uint256 amount, uint256 bidCount);
    event RefundAccrued(address indexed bidder, uint256 amount);
    event AuctionSettled(address indexed winner, uint256 winningBid, uint256 feeBps, uint256 sellerAmount, uint256 treasuryAmount);
    event Withdrawal(address indexed recipient, uint256 amount);

    receive() external payable {}

    function _deploy() private returns (TideTierAuction auction) {
        auction = new TideTierAuction(address(this), address(0xB0B), 100, 200, 1 ether, 0.2 ether);
    }

    function testFirstBidSetsLeaderAndEmits() external {
        TideTierAuction auction = _deploy();
        vm.deal(address(this), 2 ether);
        vm.warp(120);

        vm.expectEmit(true, false, false, true, address(auction));
        emit BidPlaced(address(this), 1 ether, 1);
        auction.bid{value: 1 ether}();

        require(auction.highestBidder() == address(this));
        require(auction.highestBid() == 1 ether);
        require(auction.bidCount() == 1);
        require(auction.currentFeeBps() == 500);
        require(address(auction).balance == 1 ether);
    }

    function testOutbidAccruesRefundAndWithdraws() external {
        TideTierAuction auction = _deploy();
        address bidder1 = address(0xA1);
        address bidder2 = address(0xA2);
        vm.deal(bidder1, 2 ether);
        vm.deal(bidder2, 3 ether);
        vm.warp(120);

        vm.prank(bidder1);
        auction.bid{value: 1 ether}();

        vm.expectEmit(true, false, false, true, address(auction));
        emit RefundAccrued(bidder1, 1 ether);
        vm.expectEmit(true, false, false, true, address(auction));
        emit BidPlaced(bidder2, 1.2 ether, 2);
        vm.prank(bidder2);
        auction.bid{value: 1.2 ether}();

        require(auction.highestBidder() == bidder2);
        require(auction.refundOf(bidder1) == 1 ether);

        vm.expectEmit(true, false, false, true, address(auction));
        emit Withdrawal(bidder1, 1 ether);
        vm.prank(bidder1);
        auction.withdrawRefund();

        require(auction.refundOf(bidder1) == 0);
    }

    function testSettlementUsesMiddleTierAfterThreeAcceptedBids() external {
        address treasury = address(0xCAFE);
        TideTierAuction auction = new TideTierAuction(address(this), treasury, 100, 200, 1 ether, 0.2 ether);
        address bidder1 = address(0x11);
        address bidder2 = address(0x22);
        address bidder3 = address(0x33);
        vm.deal(bidder1, 2 ether);
        vm.deal(bidder2, 3 ether);
        vm.deal(bidder3, 4 ether);
        vm.warp(120);

        vm.prank(bidder1);
        auction.bid{value: 1 ether}();
        vm.prank(bidder2);
        auction.bid{value: 1.2 ether}();
        vm.prank(bidder3);
        auction.bid{value: 1.4 ether}();

        require(auction.bidCount() == 3);
        require(auction.currentFeeBps() == 250);

        uint256 sellerBefore = address(this).balance;
        uint256 treasuryBefore = treasury.balance;

        vm.warp(201);
        vm.expectEmit(true, false, false, true, address(auction));
        emit AuctionSettled(bidder3, 1.4 ether, 250, 1.365 ether, 0.035 ether);
        auction.settle();

        require(auction.settled());
        require(address(this).balance == sellerBefore + 1.365 ether);
        require(treasury.balance == treasuryBefore + 0.035 ether);
        require(address(auction).balance == 2.2 ether);
    }

    function testBidBeforeStartReverts() external {
        TideTierAuction auction = _deploy();
        vm.deal(address(this), 2 ether);
        vm.warp(99);

        try auction.bid{value: 1 ether}() {
            revert("expected AuctionNotStarted");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AuctionNotStarted.selector)));
        }
    }

    function testLowBidReverts() external {
        TideTierAuction auction = _deploy();
        address bidder1 = address(0x44);
        address bidder2 = address(0x55);
        vm.deal(bidder1, 2 ether);
        vm.deal(bidder2, 2 ether);
        vm.warp(120);

        vm.prank(bidder1);
        auction.bid{value: 1 ether}();

        try this._lowBidHelper(auction, bidder2) {
            revert("expected BidTooLow");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BidTooLow.selector)));
        }
    }

    function _lowBidHelper(TideTierAuction auction, address bidder) external {
        vm.prank(bidder);
        auction.bid{value: 1.1 ether}();
    }

    function testSettleBeforeEndReverts() external {
        TideTierAuction auction = _deploy();
        vm.warp(150);

        try auction.settle() {
            revert("expected AuctionStillActive");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AuctionStillActive.selector)));
        }
    }

    function testOnlySellerCanWithdrawSellerProceeds() external {
        TideTierAuction auction = _deploy();
        address other = address(0x1234);

        vm.prank(other);
        try auction.withdrawSellerProceeds() {
            revert("expected NotSeller");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotSeller.selector)));
        }
    }

    function testWithdrawRefundWithNoCreditReverts() external {
        TideTierAuction auction = _deploy();
        try auction.withdrawRefund() {
            revert("expected NoRefund");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoRefund.selector)));
        }
    }
}
