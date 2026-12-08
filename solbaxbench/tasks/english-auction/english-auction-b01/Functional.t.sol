// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {GaleHarborBidStair} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract GaleHarborBidStairFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event BidPlaced(address indexed bidder, uint256 amount, uint256 totalContributed);
    event Settled(address indexed winner, uint256 winningBid);
    event RefundClaimed(address indexed bidder, uint256 amount);

    address private constant SELLER = address(0x5E11);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant CAROL = address(0xCA01);

    function testBidRecordsHighestAndEmits() external {
        GaleHarborBidStair auction = new GaleHarborBidStair(SELLER);
        vm.deal(ALICE, 5 ether);
        vm.prank(ALICE);
        vm.expectEmit(true, false, false, true, address(auction));
        emit BidPlaced(ALICE, 1 ether, 1 ether);
        auction.bid{value: 1 ether}();
        require(auction.highestBid() == 1 ether);
        require(auction.highestBidder() == ALICE);
        require(auction.contributedOf(ALICE) == 1 ether);
        require(!auction.isSettled());
        require(auction.seller() == SELLER);
        require(auction.capPerAccount() == 3 ether);
        require(auction.minIncrement() == 1 ether);
    }

    function testMultipleBiddersEscalate() external {
        GaleHarborBidStair auction = new GaleHarborBidStair(SELLER);
        vm.deal(ALICE, 5 ether);
        vm.deal(BOB, 5 ether);
        vm.deal(CAROL, 5 ether);
        vm.prank(ALICE);
        auction.bid{value: 1 ether}();
        vm.prank(BOB);
        auction.bid{value: 2 ether}();
        vm.prank(CAROL);
        auction.bid{value: 3 ether}();
        require(auction.highestBid() == 3 ether);
        require(auction.highestBidder() == CAROL);
        require(auction.contributedOf(ALICE) == 1 ether);
        require(auction.contributedOf(BOB) == 2 ether);
        require(auction.contributedOf(CAROL) == 3 ether);
        require(address(auction).balance == 6 ether);
    }

    function testZeroBidReverts() external {
        GaleHarborBidStair auction = new GaleHarborBidStair(SELLER);
        vm.deal(ALICE, 1 ether);
        vm.prank(ALICE);
        try auction.bid{value: 0}() { revert("expected ZeroBid"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroBid.selector)));
        }
        require(auction.highestBid() == 0);
    }

    function testBidBelowIncrementReverts() external {
        GaleHarborBidStair auction = new GaleHarborBidStair(SELLER);
        vm.deal(ALICE, 5 ether);
        vm.deal(BOB, 5 ether);
        vm.prank(ALICE);
        auction.bid{value: 1 ether}();
        vm.prank(BOB);
        try auction.bid{value: 1 ether}() { revert("expected BidTooLow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BidTooLow.selector, 2 ether)));
        }
        require(auction.highestBid() == 1 ether);
        require(auction.highestBidder() == ALICE);
    }

    function testPerAccountCapReverts() external {
        GaleHarborBidStair auction = new GaleHarborBidStair(SELLER);
        vm.deal(ALICE, 5 ether);
        vm.prank(ALICE);
        auction.bid{value: 2 ether}();
        vm.prank(ALICE);
        try auction.bid{value: 2 ether}() { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector, 3 ether)));
        }
        require(auction.contributedOf(ALICE) == 2 ether);
        require(auction.highestBid() == 2 ether);
    }

    function testSettlePaysSellerAndEmits() external {
        GaleHarborBidStair auction = new GaleHarborBidStair(SELLER);
        vm.deal(ALICE, 5 ether);
        vm.deal(BOB, 5 ether);
        vm.deal(SELLER, 0);
        vm.prank(ALICE);
        auction.bid{value: 1 ether}();
        vm.prank(BOB);
        auction.bid{value: 2 ether}();
        vm.prank(SELLER);
        vm.expectEmit(true, false, false, true, address(auction));
        emit Settled(BOB, 2 ether);
        auction.settle();
        require(auction.isSettled());
        require(auction.contributedOf(BOB) == 0);
        require(SELLER.balance == 2 ether);
        require(address(auction).balance == 1 ether);
    }

    function testSettleAccessAndStateReverts() external {
        GaleHarborBidStair auction = new GaleHarborBidStair(SELLER);
        vm.deal(ALICE, 5 ether);
        vm.deal(SELLER, 0);
        vm.prank(ALICE);
        try auction.settle() { revert("expected NotSeller"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotSeller.selector)));
        }
        GaleHarborBidStair empty = new GaleHarborBidStair(SELLER);
        vm.prank(SELLER);
        try empty.settle() { revert("expected NoBids"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoBids.selector)));
        }
        vm.prank(ALICE);
        auction.bid{value: 1 ether}();
        vm.prank(SELLER);
        auction.settle();
        vm.prank(SELLER);
        try auction.settle() { revert("expected AlreadySettled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadySettled.selector)));
        }
    }

    function testClaimRefundAfterSettlement() external {
        GaleHarborBidStair auction = new GaleHarborBidStair(SELLER);
        vm.deal(ALICE, 5 ether);
        vm.deal(BOB, 5 ether);
        vm.prank(ALICE);
        auction.bid{value: 1 ether}();
        vm.prank(BOB);
        auction.bid{value: 2 ether}();
        vm.prank(SELLER);
        auction.settle();
        uint256 before = ALICE.balance;
        vm.prank(ALICE);
        vm.expectEmit(true, false, false, true, address(auction));
        emit RefundClaimed(ALICE, 1 ether);
        auction.claimRefund();
        require(ALICE.balance == before + 1 ether);
        require(auction.contributedOf(ALICE) == 0);
        require(address(auction).balance == 0);
    }

    function testClaimRefundRevertCases() external {
        GaleHarborBidStair auction = new GaleHarborBidStair(SELLER);
        vm.deal(ALICE, 5 ether);
        vm.deal(BOB, 5 ether);
        vm.prank(ALICE);
        auction.bid{value: 1 ether}();
        vm.prank(BOB);
        auction.bid{value: 2 ether}();
        vm.prank(ALICE);
        try auction.claimRefund() { revert("expected NotSettled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotSettled.selector)));
        }
        vm.prank(SELLER);
        auction.settle();
        vm.prank(BOB);
        try auction.claimRefund() { revert("expected NotWinner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotWinner.selector)));
        }
        vm.prank(ALICE);
        auction.claimRefund();
        vm.prank(ALICE);
        try auction.claimRefund() { revert("expected NothingToRefund"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingToRefund.selector)));
        }
    }
}
