// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {JuniperBatchAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract JuniperBatchAuctionFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event BidPlaced(address indexed bidder, uint256 amount);
    event ClaimAccrued(address indexed account, uint256 amount);
    event ClaimPaid(address indexed account, uint256 amount);
    event ClaimPaymentFailed(address indexed account, uint256 amount);
    event Settled(address indexed winner, uint256 winningBid);

    receive() external payable {}

    function testPlaceBidSetsHighestAndEmits() external {
        JuniperBatchAuction auction = new JuniperBatchAuction(address(0xA11CE), uint64(block.timestamp + 1 days));
        vm.deal(address(this), 2 ether);

        vm.expectEmit(true, false, false, true, address(auction));
        emit BidPlaced(address(this), 1 ether);
        auction.placeBid{value: 1 ether}(1 ether);

        require(auction.highestBidder() == address(this), "wrong highest bidder");
        require(auction.highestBid() == 1 ether, "wrong highest bid");
        require(auction.claimable(address(this)) == 0, "unexpected self claimable");
        require(address(auction).balance == 1 ether, "wrong contract balance");
    }

    function testOutbidCreatesClaimableForPriorLeader() external {
        address bidder1 = address(0xB101);
        address bidder2 = address(0xB202);
        JuniperBatchAuction auction = new JuniperBatchAuction(address(0xCAFE), uint64(block.timestamp + 1 days));

        vm.deal(bidder1, 2 ether);
        vm.deal(bidder2, 3 ether);

        vm.prank(bidder1);
        auction.placeBid{value: 1 ether}(1 ether);

        vm.expectEmit(true, false, false, true, address(auction));
        emit ClaimAccrued(bidder1, 1 ether);
        vm.prank(bidder2);
        auction.placeBid{value: 2 ether}(2 ether);

        require(auction.highestBidder() == bidder2, "wrong new leader");
        require(auction.highestBid() == 2 ether, "wrong new high bid");
        require(auction.claimable(bidder1) == 1 ether, "missing refund credit");
        require(address(auction).balance == 3 ether, "wrong accumulated balance");
    }

    function testSameHighestBidderCanRaiseByDifferenceOnly() external {
        JuniperBatchAuction auction = new JuniperBatchAuction(address(0xABCD), uint64(block.timestamp + 1 days));
        vm.deal(address(this), 3 ether);

        auction.placeBid{value: 1 ether}(1 ether);
        auction.placeBid{value: 0.5 ether}(1.5 ether);

        require(auction.highestBidder() == address(this), "leader changed");
        require(auction.highestBid() == 1.5 ether, "wrong bid after raise");
        require(auction.claimable(address(this)) == 0, "unexpected claimable");
        require(address(auction).balance == 1.5 ether, "wrong balance after raise");
    }

    function testBatchPlacesSeveralEntriesInOrder() external {
        JuniperBatchAuction auction = new JuniperBatchAuction(address(0xD00D), uint64(block.timestamp + 1 days));
        address alice = address(0xA1);
        address bob = address(0xB2);
        address carol = address(0xC3);
        address[] memory bidders = new address[](3);
        uint256[] memory amounts = new uint256[](3);
        bidders[0] = alice;
        bidders[1] = bob;
        bidders[2] = carol;
        amounts[0] = 1 ether;
        amounts[1] = 2 ether;
        amounts[2] = 3 ether;

        vm.deal(address(this), 6 ether);
        auction.placeBidBatch{value: 6 ether}(bidders, amounts);

        require(auction.highestBidder() == carol, "wrong batch leader");
        require(auction.highestBid() == 3 ether, "wrong batch high bid");
        require(auction.claimable(alice) == 1 ether, "alice credit wrong");
        require(auction.claimable(bob) == 2 ether, "bob credit wrong");
        require(auction.claimable(carol) == 0, "carol should not be credited");
        require(address(auction).balance == 6 ether, "wrong contract balance after batch");
    }

    function testWithdrawClaimablePaysCallerAndEmits() external {
        address bidder1 = address(0x1111);
        address bidder2 = address(0x2222);
        JuniperBatchAuction auction = new JuniperBatchAuction(address(0x9999), uint64(block.timestamp + 1 days));

        vm.deal(bidder1, 1 ether);
        vm.deal(bidder2, 2 ether);

        vm.prank(bidder1);
        auction.placeBid{value: 1 ether}(1 ether);
        vm.prank(bidder2);
        auction.placeBid{value: 2 ether}(2 ether);

        vm.expectEmit(true, false, false, true, address(auction));
        emit ClaimPaid(bidder1, 1 ether);
        vm.prank(bidder1);
        auction.withdrawClaimable();

        require(auction.claimable(bidder1) == 0, "credit not cleared");
        require(bidder1.balance == 1 ether, "bidder1 not paid");
    }

    function testSettleCreditsSellerAndEmits() external {
        address seller_ = address(0x5151);
        JuniperBatchAuction auction = new JuniperBatchAuction(seller_, uint64(block.timestamp + 100));
        vm.deal(address(this), 1 ether);
        auction.placeBid{value: 1 ether}(1 ether);

        vm.warp(block.timestamp + 101);

        vm.expectEmit(true, false, false, true, address(auction));
        emit ClaimAccrued(seller_, 1 ether);
        vm.expectEmit(true, false, false, true, address(auction));
        emit Settled(address(this), 1 ether);
        auction.settle();

        require(auction.settled(), "not settled");
        require(auction.claimable(seller_) == 1 ether, "seller not credited");
    }

    function testBidTooLowRevertsWithSelector() external {
        JuniperBatchAuction auction = new JuniperBatchAuction(address(0x5151), uint64(block.timestamp + 1 days));
        vm.deal(address(this), 2 ether);
        auction.placeBid{value: 1 ether}(1 ether);

        try auction.placeBid{value: 1 ether}(1 ether) {
            revert("expected BidTooLow");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BidTooLow.selector)), "wrong error");
        }
    }

    function testBatchLengthMismatchRevertsWithSelector() external {
        JuniperBatchAuction auction = new JuniperBatchAuction(address(0x5151), uint64(block.timestamp + 1 days));
        address[] memory bidders = new address[](2);
        uint256[] memory amounts = new uint256[](1);
        bidders[0] = address(0x1);
        bidders[1] = address(0x2);
        amounts[0] = 1 ether;

        try auction.placeBidBatch{value: 1 ether}(bidders, amounts) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)), "wrong error");
        }
    }

    function testValueMismatchRevertsWithSelector() external {
        JuniperBatchAuction auction = new JuniperBatchAuction(address(0x5151), uint64(block.timestamp + 1 days));
        vm.deal(address(this), 2 ether);

        try auction.placeBid{value: 0.5 ether}(1 ether) {
            revert("expected ValueMismatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ValueMismatch.selector)), "wrong error");
        }
    }

    function testWithdrawWithoutCreditRevertsWithSelector() external {
        JuniperBatchAuction auction = new JuniperBatchAuction(address(0x5151), uint64(block.timestamp + 1 days));

        try auction.withdrawClaimable() {
            revert("expected NothingToWithdraw");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingToWithdraw.selector)), "wrong error");
        }
    }

    function testSettleBeforeEndRevertsWithSelector() external {
        JuniperBatchAuction auction = new JuniperBatchAuction(address(0x5151), uint64(block.timestamp + 100));

        try auction.settle() {
            revert("expected AuctionStillActive");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AuctionStillActive.selector)), "wrong error");
        }
    }
}
