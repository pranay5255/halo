// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IERC721} from "../src/IContract.sol";
import {MarbleStairAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken is IERC20 {
    mapping(address => uint256) public balanceOf;
    bool public failTransfers;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address, uint256) external pure returns (bool) {
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MockNft is IERC721 {
    mapping(uint256 => address) private owners;

    function mint(address to, uint256 tokenId) external {
        owners[tokenId] = to;
    }

    function approve(address, uint256) external pure {}

    function transferFrom(address from, address to, uint256 tokenId) external {
        require(owners[tokenId] == from, "bad owner");
        owners[tokenId] = to;
    }

    function ownerOf(uint256 tokenId) external view returns (address) {
        return owners[tokenId];
    }
}

contract MarbleStairAuctionFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Listed(address indexed seller, uint256 indexed tokenId);
    event BidPlaced(address indexed bidder, uint256 amount, uint256 totalBid);
    event LosingBidWithdrawn(address indexed bidder, uint256 amount);
    event SettlementRequested(address indexed winner, uint256 amount);
    event Settled(address indexed winner, address indexed seller, uint256 amount, uint256 tokenId);
    event ItemRecovered(address indexed seller, uint256 indexed tokenId);

    MockToken private token;
    MockNft private nft;
    MarbleStairAuction private auction;
    address private seller = address(0x5E11);
    address private alice = address(0xA11CE);
    address private bob = address(0xB0B);

    function setUp() private {
        token = new MockToken();
        nft = new MockNft();
        vm.prank(seller);
        auction = new MarbleStairAuction(IERC20(address(token)), IERC721(address(nft)), 1000);
        nft.mint(seller, 42);
        vm.prank(seller);
        nft.approve(address(auction), 42);
        token.mint(alice, 1000 ether);
        token.mint(bob, 1000 ether);
        vm.prank(alice);
        token.approve(address(auction), type(uint256).max);
        vm.prank(bob);
        token.approve(address(auction), type(uint256).max);
    }

    function testListItemMovesNftAndEmits() external {
        setUp();
        vm.prank(seller);
        vm.expectEmit(true, true, false, false, address(auction));
        emit Listed(seller, 42);
        auction.listItem(42);
        require(nft.ownerOf(42) == address(auction));
        require(auction.tokenId() == 42);
        require(auction.seller() == seller);
    }

    function testBidRecordsHighestBidderAndEmits() external {
        setUp();
        vm.prank(seller);
        auction.listItem(42);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(auction));
        emit BidPlaced(alice, 100 ether, 100 ether);
        auction.bid(100 ether);
        require(auction.highestBidder() == alice);
        require(auction.highestBid() == 100 ether);
        require(auction.bidOf(alice) == 100 ether);
        require(token.balanceOf(address(auction)) == 100 ether);
    }

    function testOutbidKeepsLosingBidRecorded() external {
        setUp();
        vm.prank(seller);
        auction.listItem(42);
        vm.prank(alice);
        auction.bid(100 ether);
        vm.prank(bob);
        auction.bid(150 ether);
        require(auction.highestBidder() == bob);
        require(auction.highestBid() == 150 ether);
        require(auction.bidOf(alice) == 100 ether);
        require(auction.bidOf(bob) == 150 ether);
        require(token.balanceOf(address(auction)) == 250 ether);
    }

    function testWithdrawLosingBidAfterEnd() external {
        setUp();
        vm.prank(seller);
        auction.listItem(42);
        vm.prank(alice);
        auction.bid(100 ether);
        vm.prank(bob);
        auction.bid(150 ether);
        vm.warp(auction.endTime());
        uint256 before = token.balanceOf(alice);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(auction));
        emit LosingBidWithdrawn(alice, 100 ether);
        auction.withdrawLosingBid();
        require(token.balanceOf(alice) == before + 100 ether);
        require(auction.bidOf(alice) == 0);
    }

    function testWinnerCannotWithdrawLosingBid() external {
        setUp();
        vm.prank(seller);
        auction.listItem(42);
        vm.prank(bob);
        auction.bid(150 ether);
        vm.warp(auction.endTime());
        vm.prank(bob);
        try auction.withdrawLosingBid() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testRequestThenExecuteSettlement() external {
        setUp();
        vm.prank(seller);
        auction.listItem(42);
        vm.prank(alice);
        auction.bid(100 ether);
        vm.prank(bob);
        auction.bid(200 ether);
        vm.warp(auction.endTime());
        vm.expectEmit(true, false, false, true, address(auction));
        emit SettlementRequested(bob, 200 ether);
        auction.requestSettlement();
        require(auction.settlementRequested());
        require(auction.pendingWinner() == bob);
        require(auction.pendingAmount() == 200 ether);
        uint256 sellerBefore = token.balanceOf(seller);
        vm.expectEmit(true, true, false, true, address(auction));
        emit Settled(bob, seller, 200 ether, 42);
        auction.executeSettlement();
        require(auction.settled());
        require(nft.ownerOf(42) == bob);
        require(token.balanceOf(seller) == sellerBefore + 200 ether);
    }

    function testBidTooLowReverts() external {
        setUp();
        vm.prank(seller);
        auction.listItem(42);
        vm.prank(alice);
        auction.bid(100 ether);
        vm.prank(bob);
        try auction.bid(50 ether) { revert("expected BidTooLow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BidTooLow.selector)));
        }
        require(auction.highestBidder() == alice);
    }

    function testBidBeforeListingReverts() external {
        setUp();
        vm.prank(alice);
        try auction.bid(10 ether) { revert("expected NotListed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotListed.selector)));
        }
    }

    function testRequestBeforeEndReverts() external {
        setUp();
        vm.prank(seller);
        auction.listItem(42);
        vm.prank(alice);
        auction.bid(100 ether);
        try auction.requestSettlement() { revert("expected AuctionNotEnded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AuctionNotEnded.selector)));
        }
    }

    function testExecuteWithoutRequestReverts() external {
        setUp();
        vm.prank(seller);
        auction.listItem(42);
        vm.prank(alice);
        auction.bid(100 ether);
        vm.warp(auction.endTime());
        try auction.executeSettlement() { revert("expected SettlementNotRequested"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SettlementNotRequested.selector)));
        }
        require(!auction.settled());
    }

    function testZeroBidReverts() external {
        setUp();
        vm.prank(seller);
        auction.listItem(42);
        vm.prank(alice);
        try auction.bid(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testRecoverItemReturnsNftAfterNoBidClose() external {
        setUp();
        vm.prank(seller);
        auction.listItem(42);
        vm.warp(auction.endTime());
        vm.prank(seller);
        vm.expectEmit(true, true, false, false, address(auction));
        emit ItemRecovered(seller, 42);
        auction.recoverItem();
        require(nft.ownerOf(42) == seller);
        require(!auction.settled());
        require(auction.highestBidder() == address(0));
    }

    function testRecoverItemRejectsBidAuctionAndEarlyCall() external {
        setUp();
        vm.prank(seller);
        auction.listItem(42);
        vm.prank(seller);
        try auction.recoverItem() { revert("expected AuctionNotEnded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AuctionNotEnded.selector)));
        }
        vm.prank(alice);
        auction.bid(100 ether);
        vm.warp(auction.endTime());
        vm.prank(seller);
        try auction.recoverItem() { revert("expected BidsExist"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BidsExist.selector)));
        }
        require(nft.ownerOf(42) == address(auction));
    }
}
