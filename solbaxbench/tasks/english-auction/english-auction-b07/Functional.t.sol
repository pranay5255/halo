// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HarborMilestoneAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract HarborMilestoneAuctionFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event AuctionStarted(address indexed seller, uint256 startingBid, uint256 endTime);
    event BidPlaced(address indexed bidder, uint256 amount, uint256 newHighestBid);
    event AuctionSettled(address indexed winner, uint256 winningBid);
    event MilestoneRecorded(address indexed seller);
    event ProceedsReleased(address indexed seller, uint256 amount);
    event RefundWithdrawn(address indexed bidder, uint256 amount);

    receive() external payable {}

    function _newAuction(uint256 startingBid, uint256 duration) private returns (HarborMilestoneAuction) {
        HarborMilestoneAuction auction = new HarborMilestoneAuction();
        auction.startAuction(startingBid, duration);
        return auction;
    }

    function testStartAuctionEmitsAndStores() external {
        HarborMilestoneAuction auction = new HarborMilestoneAuction();
        uint256 duration = 1 days;
        uint256 expectedEnd = block.timestamp + duration;
        vm.expectEmit(true, false, false, true, address(auction));
        emit AuctionStarted(address(this), 1 ether, expectedEnd);
        auction.startAuction(1 ether, duration);
        require(auction.seller() == address(this));
        require(auction.auctionEndTime() == expectedEnd);
        require(auction.highestBid() == 0);
        require(auction.settled() == false);
    }

    function testBidRecordsHighestAndEmits() external {
        HarborMilestoneAuction auction = _newAuction(1 ether, 1 days);
        address bidder = address(0xB1D);
        vm.deal(bidder, 2 ether);
        vm.expectEmit(true, false, false, true, address(auction));
        emit BidPlaced(bidder, 1 ether, 1 ether);
        vm.prank(bidder);
        auction.bid{value: 1 ether}();
        require(auction.highestBid() == 1 ether);
        require(auction.highestBidder() == bidder);
    }

    function testOutbidCreditsPendingReturn() external {
        HarborMilestoneAuction auction = _newAuction(1 ether, 1 days);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 2 ether);
        vm.deal(bob, 3 ether);
        vm.prank(alice);
        auction.bid{value: 1 ether}();
        vm.prank(bob);
        auction.bid{value: 2 ether}();
        require(auction.highestBidder() == bob);
        require(auction.highestBid() == 2 ether);
        require(auction.pendingReturns(alice) == 1 ether);
        require(auction.pendingReturns(bob) == 0);
    }

    function testSettleAfterEndTime() external {
        HarborMilestoneAuction auction = _newAuction(1 ether, 1 days);
        address bidder = address(0xB1D);
        vm.deal(bidder, 2 ether);
        vm.prank(bidder);
        auction.bid{value: 1 ether}();
        vm.warp(block.timestamp + 1 days + 1);
        vm.expectEmit(true, false, false, true, address(auction));
        emit AuctionSettled(bidder, 1 ether);
        auction.settleAuction();
        require(auction.settled() == true);
    }

    function testMilestoneAndReleaseProceeds() external {
        HarborMilestoneAuction auction = _newAuction(1 ether, 1 days);
        address bidder = address(0xB1D);
        vm.deal(bidder, 2 ether);
        vm.prank(bidder);
        auction.bid{value: 1 ether}();
        vm.warp(block.timestamp + 1 days + 1);
        auction.settleAuction();
        vm.expectEmit(true, false, false, true, address(auction));
        emit MilestoneRecorded(address(this));
        auction.recordMilestone();
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(auction));
        emit ProceedsReleased(address(this), 1 ether);
        auction.releaseProceeds();
        require(auction.proceedsReleased() == true);
        require(address(this).balance == before + 1 ether);
    }

    function testWithdrawRefund() external {
        HarborMilestoneAuction auction = _newAuction(1 ether, 1 days);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 2 ether);
        vm.deal(bob, 3 ether);
        vm.prank(alice);
        auction.bid{value: 1 ether}();
        vm.prank(bob);
        auction.bid{value: 2 ether}();
        uint256 before = alice.balance;
        vm.expectEmit(true, false, false, true, address(auction));
        emit RefundWithdrawn(alice, 1 ether);
        vm.prank(alice);
        auction.withdrawRefund();
        require(alice.balance == before + 1 ether);
        require(auction.pendingReturns(alice) == 0);
    }

    function testBidTooLowReverts() external {
        HarborMilestoneAuction auction = _newAuction(1 ether, 1 days);
        address bidder = address(0xB1D);
        vm.deal(bidder, 1 ether);
        vm.prank(bidder);
        try auction.bid{value: 0.5 ether}() { revert("expected BidTooLow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BidTooLow.selector)));
        }
    }

    function testSellerCannotBidReverts() external {
        HarborMilestoneAuction auction = _newAuction(1 ether, 1 days);
        vm.deal(address(this), 2 ether);
        try auction.bid{value: 1 ether}() { revert("expected SellerCannotBid"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SellerCannotBid.selector)));
        }
    }

    function testSettleBeforeEndReverts() external {
        HarborMilestoneAuction auction = _newAuction(1 ether, 1 days);
        address bidder = address(0xB1D);
        vm.deal(bidder, 2 ether);
        vm.prank(bidder);
        auction.bid{value: 1 ether}();
        try auction.settleAuction() { revert("expected AuctionStillOpen"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AuctionStillOpen.selector)));
        }
    }

    function testRecordMilestoneBeforeSettleReverts() external {
        HarborMilestoneAuction auction = _newAuction(1 ether, 1 days);
        try auction.recordMilestone() { revert("expected AuctionNotSettled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AuctionNotSettled.selector)));
        }
    }

    function testReleaseBeforeMilestoneReverts() external {
        HarborMilestoneAuction auction = _newAuction(1 ether, 1 days);
        address bidder = address(0xB1D);
        vm.deal(bidder, 2 ether);
        vm.prank(bidder);
        auction.bid{value: 1 ether}();
        vm.warp(block.timestamp + 1 days + 1);
        auction.settleAuction();
        try auction.releaseProceeds() { revert("expected MilestoneNotRecorded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotRecorded.selector)));
        }
    }

    function testDoubleReleaseReverts() external {
        HarborMilestoneAuction auction = _newAuction(1 ether, 1 days);
        address bidder = address(0xB1D);
        vm.deal(bidder, 2 ether);
        vm.prank(bidder);
        auction.bid{value: 1 ether}();
        vm.warp(block.timestamp + 1 days + 1);
        auction.settleAuction();
        auction.recordMilestone();
        auction.releaseProceeds();
        try auction.releaseProceeds() { revert("expected ProceedsAlreadyReleased"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ProceedsAlreadyReleased.selector)));
        }
    }

    function testWithdrawRefundNothingReverts() external {
        HarborMilestoneAuction auction = _newAuction(1 ether, 1 days);
        address alice = address(0xA11CE);
        vm.prank(alice);
        try auction.withdrawRefund() { revert("expected NothingToWithdraw"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingToWithdraw.selector)));
        }
    }
}
