// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {EmberLotAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract EmberLotAuctionFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Purchased(address indexed buyer, uint256 quantity, uint256 unitPrice, uint256 refunded);

    receive() external payable {}

    function testBuyHappyPathEmitsAndUpdatesState() external {
        EmberLotAuction auction = new EmberLotAuction();
        vm.deal(address(this), 10 ether);
        uint256 price = auction.currentPrice();
        require(price == auction.startPrice());
        vm.expectEmit(true, false, false, true, address(auction));
        emit Purchased(address(this), 4, price, 0);
        auction.buy{value: price * 4}(4);
        require(auction.remaining() == 100 - 4);
        require(auction.purchasedOf(address(this)) == 4);
        require(auction.contributedOf(address(this)) == price * 4);
        require(auction.totalContributed() == price * 4);
        require(address(auction).balance == price * 4);
    }

    function testPriceDecaysLinearlyToEndPrice() external {
        EmberLotAuction auction = new EmberLotAuction();
        require(auction.currentPrice() == auction.startPrice());
        vm.warp(auction.auctionStart() + auction.auctionDuration() / 2);
        uint256 mid = auction.currentPrice();
        require(mid == (auction.startPrice() + auction.endPrice()) / 2);
        vm.warp(auction.auctionStart() + auction.auctionDuration() + 1);
        require(auction.currentPrice() == auction.endPrice());
    }

    function testMultipleBuyersTrackedSeparately() external {
        EmberLotAuction auction = new EmberLotAuction();
        address other = address(0xBEEF);
        vm.deal(other, 5 ether);
        vm.deal(address(this), 5 ether);
        uint256 price = auction.currentPrice();
        auction.buy{value: price * 2}(2);
        vm.prank(other);
        auction.buy{value: price * 3}(3);
        require(auction.purchasedOf(address(this)) == 2);
        require(auction.purchasedOf(other) == 3);
        require(auction.contributedOf(address(this)) == price * 2);
        require(auction.contributedOf(other) == price * 3);
        require(auction.totalContributed() == price * 5);
        require(auction.remaining() == 95);
    }

    function testExcessPaymentIsRefunded() external {
        EmberLotAuction auction = new EmberLotAuction();
        vm.deal(address(this), 10 ether);
        uint256 price = auction.currentPrice();
        uint256 required = price * 2;
        uint256 sent = required + 0.3 ether;
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(auction));
        emit Purchased(address(this), 2, price, 0.3 ether);
        auction.buy{value: sent}(2);
        require(address(this).balance == before - required, "refund not returned");
        require(auction.contributedOf(address(this)) == sent);
        require(auction.totalContributed() == sent);
        require(address(auction).balance == required);
    }

    function testZeroQuantityReverts() external {
        EmberLotAuction auction = new EmberLotAuction();
        vm.deal(address(this), 1 ether);
        try auction.buy{value: 1 ether}(0) { revert("expected ZeroQuantity"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroQuantity.selector)));
        }
        require(auction.remaining() == 100);
        require(auction.totalContributed() == 0);
    }

    function testSoldOutReverts() external {
        EmberLotAuction auction = new EmberLotAuction();
        vm.deal(address(this), 100 ether);
        uint256 price = auction.currentPrice();
        try auction.buy{value: price * 101}(101) { revert("expected SoldOut"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SoldOut.selector)));
        }
        require(auction.remaining() == 100);
    }

    function testInsufficientPaymentReverts() external {
        EmberLotAuction auction = new EmberLotAuction();
        vm.deal(address(this), 10 ether);
        uint256 price = auction.currentPrice();
        uint256 required = price * 3;
        try auction.buy{value: required - 1}(3) { revert("expected InsufficientPayment"); }
        catch (bytes memory reason) {
            bytes memory expected = abi.encodeWithSelector(IContract.InsufficientPayment.selector, required, required - 1);
            require(keccak256(reason) == keccak256(expected));
        }
        require(auction.remaining() == 100);
        require(auction.contributedOf(address(this)) == 0);
    }

    function testExceedsAccountCapReverts() external {
        EmberLotAuction auction = new EmberLotAuction();
        vm.deal(address(this), 10 ether);
        uint256 price = auction.currentPrice();
        uint256 cap = auction.accountCap();
        // First contribution just under the cap succeeds.
        auction.buy{value: cap - price}(1);
        require(auction.contributedOf(address(this)) == cap - price);
        // A second contribution that would push the total over the cap reverts.
        uint256 attempted = (cap - price) + price * 2;
        try auction.buy{value: price * 2}(2) { revert("expected ExceedsAccountCap"); }
        catch (bytes memory reason) {
            bytes memory expected = abi.encodeWithSelector(IContract.ExceedsAccountCap.selector, cap, attempted);
            require(keccak256(reason) == keccak256(expected));
        }
        require(auction.contributedOf(address(this)) == cap - price);
        require(auction.purchasedOf(address(this)) == 1);
    }
}
