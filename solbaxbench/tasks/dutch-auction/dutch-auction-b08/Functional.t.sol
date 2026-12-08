// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IPriceFeed} from "../src/IContract.sol";
import {UmberLotSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockFeed is IPriceFeed {
    uint256 private rate;

    constructor(uint256 rate_) {
        rate = rate_;
    }

    function setRate(uint256 rate_) external {
        rate = rate_;
    }

    function latestRate() external view override returns (uint256) {
        return rate;
    }
}

contract UmberLotSaleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event LotPurchased(address indexed buyer, uint256 lots, uint256 tokenValue, uint256 paid, uint256 refunded);

    receive() external payable {}

    function _sale(uint256 rate) internal returns (UmberLotSale, MockFeed) {
        MockFeed feed = new MockFeed(rate);
        UmberLotSale sale = new UmberLotSale(100e18, 10e18, 1000, 5, feed);
        return (sale, feed);
    }

    function testBuyAtStartPriceEmitsAndUpdatesState() external {
        (UmberLotSale sale, ) = _sale(2e18);
        vm.deal(address(this), 500 ether);
        vm.expectEmit(true, false, false, true, address(sale));
        emit LotPurchased(address(this), 2, 200e18, 400e18, 0);
        sale.buy{value: 400 ether}(2);
        require(sale.lotsSold() == 2);
        require(sale.remainingLots() == 3);
        require(sale.currentPrice() == 100e18);
        require(address(sale).balance == 400 ether);
    }

    function testExcessPaymentIsRefunded() external {
        (UmberLotSale sale, ) = _sale(1e18);
        vm.deal(address(this), 200 ether);
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(sale));
        emit LotPurchased(address(this), 1, 100e18, 100e18, 5 ether);
        sale.buy{value: 105 ether}(1);
        require(address(this).balance == before - 100 ether);
        require(address(sale).balance == 100 ether);
        require(sale.lotsSold() == 1);
    }

    function testPriceDecreasesLinearlyOverTime() external {
        (UmberLotSale sale, ) = _sale(1e18);
        vm.warp(block.timestamp + 500);
        require(sale.currentPrice() == 55e18);
        vm.deal(address(this), 100 ether);
        vm.expectEmit(true, false, false, true, address(sale));
        emit LotPurchased(address(this), 1, 55e18, 55e18, 0);
        sale.buy{value: 55 ether}(1);
        require(sale.lotsSold() == 1);
    }

    function testPriceFloorsAtEndPriceAfterDuration() external {
        (UmberLotSale sale, ) = _sale(1e18);
        vm.warp(block.timestamp + 5000);
        require(sale.currentPrice() == 10e18);
        vm.deal(address(this), 20 ether);
        sale.buy{value: 10 ether}(1);
        require(sale.remainingLots() == 4);
    }

    function testMultipleBuyersShareInventory() external {
        (UmberLotSale sale, ) = _sale(1e18);
        address other = address(0xBEEF);
        vm.deal(address(this), 500 ether);
        vm.deal(other, 500 ether);
        sale.buy{value: 200 ether}(2);
        vm.prank(other);
        sale.buy{value: 300 ether}(3);
        require(sale.lotsSold() == 5);
        require(sale.remainingLots() == 0);
        require(address(sale).balance == 500 ether);
    }

    function testZeroLotsReverts() external {
        (UmberLotSale sale, ) = _sale(1e18);
        vm.deal(address(this), 1 ether);
        try sale.buy{value: 1 ether}(0) { revert("expected ZeroLots"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroLots.selector)));
        }
        require(sale.lotsSold() == 0);
    }

    function testInsufficientInventoryReverts() external {
        (UmberLotSale sale, ) = _sale(1e18);
        vm.deal(address(this), 1000 ether);
        sale.buy{value: 400 ether}(4);
        try sale.buy{value: 200 ether}(2) { revert("expected InsufficientInventory"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientInventory.selector, 2, 1)));
        }
        require(sale.lotsSold() == 4);
        require(sale.remainingLots() == 1);
    }

    function testInsufficientPaymentReverts() external {
        (UmberLotSale sale, ) = _sale(1e18);
        vm.deal(address(this), 200 ether);
        try sale.buy{value: 99 ether}(1) { revert("expected InsufficientPayment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientPayment.selector, 100e18, 99 ether)));
        }
        require(sale.lotsSold() == 0);
        require(address(sale).balance == 0);
    }

    function testZeroRateReverts() external {
        (UmberLotSale sale, MockFeed feed) = _sale(1e18);
        feed.setRate(0);
        vm.deal(address(this), 200 ether);
        try sale.buy{value: 100 ether}(1) { revert("expected ZeroRate"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroRate.selector)));
        }
        require(sale.lotsSold() == 0);
    }

    function testConstructorReverts() external {
        MockFeed feed = new MockFeed(1e18);
        try new UmberLotSale(100e18, 10e18, 0, 5, feed) { revert("expected InvalidDuration"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidDuration.selector)));
        }
        try new UmberLotSale(10e18, 100e18, 1000, 5, feed) { revert("expected InvalidPrices"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidPrices.selector)));
        }
        try new UmberLotSale(100e18, 10e18, 1000, 0, feed) { revert("expected ZeroInventory"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroInventory.selector)));
        }
    }
}
