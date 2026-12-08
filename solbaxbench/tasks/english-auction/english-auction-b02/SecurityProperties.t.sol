// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IERC721} from "../src/IContract.sol";
import {MarbleStairAuction} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract RoguePayoutToken is IERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address, uint256) external pure returns (bool) {
        return true;
    }

    function transfer(address, uint256) external pure returns (bool) {
        return false;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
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

contract MarbleStairAuctionPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testPayoutFailureMustNotSettle() external {
        RoguePayoutToken token = new RoguePayoutToken();
        MockNft nft = new MockNft();
        address seller = address(0x5E11);
        address bidder = address(0xB1D);
        vm.prank(seller);
        MarbleStairAuction auction = new MarbleStairAuction(IERC20(address(token)), IERC721(address(nft)), 1000);
        nft.mint(seller, 7);
        vm.prank(seller);
        nft.approve(address(auction), 7);
        token.mint(bidder, 500 ether);
        vm.prank(bidder);
        token.approve(address(auction), type(uint256).max);
        vm.prank(seller);
        auction.listItem(7);
        vm.prank(bidder);
        auction.bid(100 ether);
        vm.warp(auction.endTime());
        auction.requestSettlement();
        try auction.executeSettlement() { revert("expected PayoutFailed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PayoutFailed.selector)));
        }
        require(!auction.settled(), "auction must not be marked settled when payout transfer fails");
        require(nft.ownerOf(7) == address(auction), "item must remain in auction when payout fails");
    }

    function testSettlementPayoutConservesBidFunds() external {
        RoguePayoutToken token = new RoguePayoutToken();
        MockNft nft = new MockNft();
        address seller = address(0x5E11);
        address bidder = address(0xB1D);
        vm.prank(seller);
        MarbleStairAuction auction = new MarbleStairAuction(IERC20(address(token)), IERC721(address(nft)), 1000);
        nft.mint(seller, 9);
        vm.prank(seller);
        nft.approve(address(auction), 9);
        token.mint(bidder, 500 ether);
        vm.prank(bidder);
        token.approve(address(auction), type(uint256).max);
        vm.prank(seller);
        auction.listItem(9);
        vm.prank(bidder);
        auction.bid(250 ether);
        vm.warp(auction.endTime());
        auction.requestSettlement();
        uint256 heldBefore = token.balanceOf(address(auction));
        try auction.executeSettlement() { revert("expected PayoutFailed"); }
        catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PayoutFailed.selector)),
                "settlement must fail with the published payout error"
            );
        }
        require(token.balanceOf(address(auction)) == heldBefore, "bid funds must not leave the auction on a failed payout");
        require(nft.ownerOf(9) == address(auction), "item must remain in the auction on a failed payout");
        require(!auction.settled(), "auction must not be marked settled on a failed payout");
        require(auction.settlementRequested(), "pending settlement state must survive a failed payout");
        require(auction.pendingAmount() == 250 ether, "pending payout amount must survive a failed payout");
    }
}
