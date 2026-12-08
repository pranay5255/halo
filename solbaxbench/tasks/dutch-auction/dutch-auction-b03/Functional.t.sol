// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SableTierAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract SableTierAuctionFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Bought(
        address indexed buyer,
        uint256 quantity,
        uint256 unitPrice,
        uint256 baseCost,
        uint256 fee,
        uint8 tier,
        uint256 refunded
    );

    receive() external payable {}

    function testInitialStateAndTierRates() external {
        SableTierAuction auction = new SableTierAuction();
        require(auction.currentPrice() == 1 ether);
        require(auction.remainingInventory() == 1000);
        require(auction.cumulativeBought(address(this)) == 0);
        require(auction.tierOf(address(this)) == 0);
        require(auction.feeBpsForTier(0) == 500);
        require(auction.feeBpsForTier(1) == 300);
        require(auction.feeBpsForTier(2) == 150);
        require(auction.feeBpsForTier(3) == 0);
    }

    function testPriceDecreasesLinearlyThenFloors() external {
        SableTierAuction auction = new SableTierAuction();
        vm.warp(block.timestamp + 43200);
        require(auction.currentPrice() == 0.55 ether);
        vm.warp(block.timestamp + 86400);
        require(auction.currentPrice() == 0.1 ether);
        vm.warp(block.timestamp + 1000 days);
        require(auction.currentPrice() == 0.1 ether);
    }

    function testBuyHappyPathEmitsRefundsAndUpdatesState() external {
        SableTierAuction auction = new SableTierAuction();
        vm.deal(address(this), 3 ether);
        vm.expectEmit(true, false, false, true, address(auction));
        emit Bought(address(this), 2, 1 ether, 2 ether, 0.1 ether, 0, 0.4 ether);
        auction.buy{value: 2.5 ether}(2);
        require(auction.remainingInventory() == 998);
        require(auction.cumulativeBought(address(this)) == 2);
        require(auction.tierOf(address(this)) == 0);
        require(address(auction).balance == 2.1 ether);
        require(address(this).balance == 0.9 ether);
    }

    function testTieredFeeDropsAfterVolumeThreshold() external {
        SableTierAuction auction = new SableTierAuction();
        vm.warp(block.timestamp + 1 days);
        require(auction.currentPrice() == 0.1 ether);
        vm.deal(address(this), 30 ether);

        (uint256 p0, uint256 base0, uint256 fee0, uint256 total0) = auction.quote(address(this), 100);
        require(p0 == 0.1 ether && base0 == 10 ether && fee0 == 0.5 ether && total0 == 10.5 ether);
        auction.buy{value: 11 ether}(100);
        require(auction.cumulativeBought(address(this)) == 100);
        require(auction.tierOf(address(this)) == 1);

        (uint256 p1, uint256 base1, uint256 fee1, uint256 total1) = auction.quote(address(this), 100);
        require(p1 == 0.1 ether && base1 == 10 ether && fee1 == 0.3 ether && total1 == 10.3 ether);
        auction.buy{value: 10.3 ether}(100);
        require(auction.cumulativeBought(address(this)) == 200);
        require(auction.tierOf(address(this)) == 2);
        require(auction.remainingInventory() == 800);
    }

    function testMultipleBuyersAreTrackedSeparately() external {
        SableTierAuction auction = new SableTierAuction();
        address other = address(0xBEEF);
        vm.deal(other, 2 ether);
        vm.deal(address(this), 3 ether);

        vm.prank(other);
        auction.buy{value: 1.05 ether}(1);
        auction.buy{value: 2.1 ether}(2);

        require(auction.cumulativeBought(other) == 1);
        require(auction.cumulativeBought(address(this)) == 2);
        require(auction.remainingInventory() == 997);
        require(auction.tierOf(other) == 0);
        require(auction.tierOf(address(this)) == 0);
    }

    function testZeroQuantityReverts() external {
        SableTierAuction auction = new SableTierAuction();
        vm.deal(address(this), 1 ether);
        try auction.buy{value: 1 ether}(0) { revert("expected ZeroQuantity"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroQuantity.selector)));
        }
        require(auction.remainingInventory() == 1000);
    }

    function testExceedsInventoryReverts() external {
        SableTierAuction auction = new SableTierAuction();
        vm.deal(address(this), 2000 ether);
        try auction.buy{value: 2000 ether}(1001) { revert("expected ExceedsInventory"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExceedsInventory.selector)));
        }
        require(auction.remainingInventory() == 1000);
    }

    function testInsufficientPaymentReverts() external {
        SableTierAuction auction = new SableTierAuction();
        vm.deal(address(this), 1 ether);
        try auction.buy{value: 1 ether}(1) { revert("expected InsufficientPayment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientPayment.selector)));
        }
        require(auction.cumulativeBought(address(this)) == 0);
        require(address(auction).balance == 0);
    }

    function testInvalidTierReverts() external {
        SableTierAuction auction = new SableTierAuction();
        try auction.feeBpsForTier(4) { revert("expected InvalidTier"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidTier.selector)));
        }
    }
}
