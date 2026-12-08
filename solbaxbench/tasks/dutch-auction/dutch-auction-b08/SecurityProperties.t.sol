// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IPriceFeed} from "../src/IContract.sol";
import {UmberLotSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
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

contract UmberLotSalePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testPaymentBelowExactConvertedValueMustRevert() external {
        MockFeed feed = new MockFeed(1e18 + 1);
        UmberLotSale sale = new UmberLotSale(3, 3, 1000, 10, feed);
        vm.deal(address(this), 1 ether);
        uint256 tokenValue = 3;
        uint256 exact = tokenValue * (1e18 + 1);
        uint256 fullWei = (exact + 1e18 - 1) / 1e18;
        require(fullWei == 4, "expected ceil of 4 wei");
        try sale.buy{value: fullWei - 1}(1) { revert("accepted payment below exact converted value"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientPayment.selector, fullWei, fullWei - 1)));
        }
        require(sale.lotsSold() == 0, "lot sold below exact value");
        require(address(sale).balance == 0, "sale kept underpayment");
    }

    function testExactCeilPaymentSucceedsWithNoRefundLoss() external {
        MockFeed feed = new MockFeed(1e18 + 1);
        UmberLotSale sale = new UmberLotSale(3, 3, 1000, 10, feed);
        vm.deal(address(this), 1 ether);
        uint256 fullWei = 4;
        sale.buy{value: fullWei}(1);
        require(sale.lotsSold() == 1);
        require(sale.remainingLots() == 9);
        require(address(sale).balance == fullWei, "sale did not keep the full rounded-up value");
    }

    function testInventoryNeverExceedsTotalAcrossBuyers() external {
        MockFeed feed = new MockFeed(2e18);
        UmberLotSale sale = new UmberLotSale(100e18, 10e18, 1000, 5, feed);
        address buyerA = address(0xA11CE);
        address buyerB = address(0xB0B);
        vm.deal(buyerA, 1000 ether);
        vm.deal(buyerB, 1000 ether);
        vm.prank(buyerA);
        sale.buy{value: 400 ether}(2);
        vm.prank(buyerB);
        sale.buy{value: 600 ether}(3);
        require(sale.lotsSold() + sale.remainingLots() == 5);
        require(sale.lotsSold() == 5);
        vm.deal(buyerA, 1000 ether);
        vm.prank(buyerA);
        try sale.buy{value: 200 ether}(1) { revert("sold beyond inventory"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientInventory.selector, 1, 0)));
        }
        require(address(sale).balance == 1000 ether);
    }
}
