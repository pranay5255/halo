// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {NorthlightTimelockAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract NorthlightTimelockAuctionFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Initialized(address indexed seller);
    event Funded(address indexed from, uint256 amount);
    event AuctionStarted(uint256 endTime);
    event BidPlaced(address indexed bidder, uint256 amount);
    event PreviousBidRefunded(address indexed bidder, uint256 amount);
    event SettlementRequested(uint256 requestedAt);
    event Settled(address indexed winner, uint256 amount);

    receive() external payable {}

    function testInitializeSetsSellerAndEmits() external {
        NorthlightTimelockAuction auction = new NorthlightTimelockAuction();
        vm.expectEmit(true, false, false, false, address(auction));
        emit Initialized(address(this));
        auction.initialize();
        require(auction.isInitialized());
        require(auction.seller() == address(this));
    }

    function testSecondInitializeReverts() external {
        NorthlightTimelockAuction auction = new NorthlightTimelockAuction();
        auction.initialize();
        try auction.initialize() { revert("expected AlreadyInitialized"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyInitialized.selector)));
        }
    }

    function testFundBySellerEmitsAndHoldsEth() external {
        NorthlightTimelockAuction auction = new NorthlightTimelockAuction();
        auction.initialize();
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, false, false, true, address(auction));
        emit Funded(address(this), 2 ether);
        auction.fund{value: 2 ether}();
        require(address(auction).balance == 2 ether);
    }

    function testFundFromNonSellerAndZeroAmountRevert() external {
        NorthlightTimelockAuction auction = new NorthlightTimelockAuction();
        auction.initialize();
        address other = address(0xBEEF);
        vm.deal(other, 1 ether);
        vm.prank(other);
        try auction.fund{value: 1 ether}() { revert("expected NotSeller"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotSeller.selector)));
        }
        vm.deal(address(this), 1 ether);
        try auction.fund{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testStartAuctionSetsEndEmitsAndGuards() external {
        NorthlightTimelockAuction auction = new NorthlightTimelockAuction();
        auction.initialize();
        uint256 start = block.timestamp;
        vm.expectEmit(false, false, false, true, address(auction));
        emit AuctionStarted(start + 100);
        auction.startAuction(100);
        require(auction.isActive());
        require(auction.endTime() == start + 100);
        try auction.startAuction(50) { revert("expected AuctionAlreadyActive"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AuctionAlreadyActive.selector)));
        }
    }

    function testZeroDurationReverts() external {
        NorthlightTimelockAuction auction = new NorthlightTimelockAuction();
        auction.initialize();
        try auction.startAuction(0) { revert("expected InvalidDuration"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidDuration.selector)));
        }
        require(!auction.isActive());
    }

    function testBidsTrackHighestAndRefundPrevious() external {
        NorthlightTimelockAuction auction = new NorthlightTimelockAuction();
        auction.initialize();
        auction.startAuction(1000);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 3 ether);
        vm.deal(bob, 3 ether);
        vm.prank(alice);
        auction.bid{value: 1 ether}();
        require(auction.highestBidder() == alice);
        require(auction.highestBid() == 1 ether);

        uint256 aliceBefore = alice.balance;
        vm.expectEmit(true, false, false, true, address(auction));
        emit PreviousBidRefunded(alice, 1 ether);
        vm.expectEmit(true, false, false, true, address(auction));
        emit BidPlaced(bob, 2 ether);
        vm.prank(bob);
        auction.bid{value: 2 ether}();
        require(auction.highestBidder() == bob);
        require(auction.highestBid() == 2 ether);
        require(alice.balance == aliceBefore + 1 ether);
        require(address(auction).balance == 2 ether);
    }

    function testBidGuardsRevert() external {
        NorthlightTimelockAuction auction = new NorthlightTimelockAuction();
        auction.initialize();
        address bidder = address(0xD1D);
        vm.deal(bidder, 5 ether);
        try auction.bid{value: 1 ether}() { revert("expected AuctionNotActive"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AuctionNotActive.selector)));
        }
        auction.startAuction(100);
        vm.prank(bidder);
        try auction.bid{value: 0}() { revert("expected ZeroBid"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroBid.selector)));
        }
        vm.prank(bidder);
        auction.bid{value: 1 ether}();
        vm.prank(bidder);
        try auction.bid{value: 1 ether}() { revert("expected BidTooLow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BidTooLow.selector)));
        }
        vm.warp(block.timestamp + 100);
        vm.prank(bidder);
        try auction.bid{value: 2 ether}() { revert("expected AuctionEnded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AuctionEnded.selector)));
        }
    }

    function testRequestSettlementGuardsAndEmit() external {
        NorthlightTimelockAuction auction = new NorthlightTimelockAuction();
        auction.initialize();
        auction.startAuction(100);
        try auction.requestSettlement() { revert("expected AuctionEnded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AuctionEnded.selector)));
        }
        vm.warp(block.timestamp + 100);
        uint256 at = block.timestamp;
        vm.expectEmit(false, false, false, true, address(auction));
        emit SettlementRequested(at);
        auction.requestSettlement();
        require(auction.settlementRequested());
        require(auction.settlementRequestedAt() == at);
        try auction.requestSettlement() { revert("expected SettlementNotRequested"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SettlementNotRequested.selector)));
        }
    }

    function testExecuteSettlementTooEarlyThenSettles() external {
        NorthlightTimelockAuction auction = new NorthlightTimelockAuction();
        auction.initialize();
        vm.deal(address(this), 10 ether);
        auction.fund{value: 5 ether}();
        auction.startAuction(100);
        address bidder = address(0xCAFE);
        vm.deal(bidder, 3 ether);
        vm.prank(bidder);
        auction.bid{value: 2 ether}();
        vm.warp(block.timestamp + 100);
        auction.requestSettlement();
        try auction.executeSettlement() { revert("expected SettlementTooEarly"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SettlementTooEarly.selector)));
        }
        vm.warp(block.timestamp + auction.settlementDelay());
        uint256 sellerBefore = address(this).balance;
        vm.expectEmit(true, false, false, true, address(auction));
        emit Settled(bidder, 2 ether);
        auction.executeSettlement();
        require(auction.isSettled());
        require(!auction.isActive());
        require(auction.highestBidder() == address(0));
        require(auction.highestBid() == 0);
        require(address(this).balance == sellerBefore + 2 ether);
        require(address(auction).balance == 5 ether);
        try auction.executeSettlement() { revert("expected AuctionNotActive"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AuctionNotActive.selector)));
        }
    }

    function testExecuteWithoutBidsReverts() external {
        NorthlightTimelockAuction auction = new NorthlightTimelockAuction();
        auction.initialize();
        auction.startAuction(10);
        vm.warp(block.timestamp + 10);
        auction.requestSettlement();
        vm.warp(block.timestamp + auction.settlementDelay());
        try auction.executeSettlement() { revert("expected NoBids"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoBids.selector)));
        }
    }
}
