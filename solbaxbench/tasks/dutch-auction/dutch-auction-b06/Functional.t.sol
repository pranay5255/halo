// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {DuskBatchLotSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract DuskBatchLotSaleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event LotBatchPurchased(address indexed buyer, uint256 totalQuantity, uint256 totalCost, uint256 refunded);

    receive() external payable {}

    function testInitialState() external {
        DuskBatchLotSale sale = new DuskBatchLotSale();
        require(sale.saleStart() == block.timestamp, "start timestamp");
        require(sale.currentPrice() == 2 ether, "start price");
        require(sale.remainingLots() == 40, "initial inventory");
    }

    function testBuyBatchHappyPath() external {
        DuskBatchLotSale sale = new DuskBatchLotSale();
        vm.deal(address(this), 20 ether);
        uint256[] memory q = new uint256[](2);
        q[0] = 3;
        q[1] = 2;
        vm.expectEmit(true, false, false, true, address(sale));
        emit LotBatchPurchased(address(this), 5, 10 ether, 0);
        sale.buyBatch{value: 10 ether}(q);
        require(sale.remainingLots() == 35, "inventory reduced by batch sum");
        require(address(sale).balance == 10 ether, "exact payment kept");
    }

    function testBuyBatchRefundsExcessPayment() external {
        DuskBatchLotSale sale = new DuskBatchLotSale();
        vm.deal(address(this), 20 ether);
        uint256[] memory q = new uint256[](2);
        q[0] = 3;
        q[1] = 2;
        vm.expectEmit(true, false, false, true, address(sale));
        emit LotBatchPurchased(address(this), 5, 10 ether, 2 ether);
        sale.buyBatch{value: 12 ether}(q);
        require(sale.remainingLots() == 35, "inventory reduced");
        require(address(sale).balance == 10 ether, "only cost kept after refund");
    }

    function testSingleEntryBatchWorks() external {
        DuskBatchLotSale sale = new DuskBatchLotSale();
        vm.deal(address(this), 5 ether);
        uint256[] memory q = new uint256[](1);
        q[0] = 1;
        vm.expectEmit(true, false, false, true, address(sale));
        emit LotBatchPurchased(address(this), 1, 2 ether, 0);
        sale.buyBatch{value: 2 ether}(q);
        require(sale.remainingLots() == 39, "one lot sold");
        require(address(sale).balance == 2 ether, "payment kept");
    }

    function testPriceDecreasesLinearlyToFloor() external {
        DuskBatchLotSale sale = new DuskBatchLotSale();
        uint256 start = sale.saleStart();
        require(sale.currentPrice() == 2 ether, "price at start");
        vm.warp(start + 12 hours);
        require(sale.currentPrice() == 1.125 ether, "halfway price");
        vm.warp(start + 1 days);
        require(sale.currentPrice() == 0.25 ether, "floor at duration end");
        vm.warp(start + 30 days);
        require(sale.currentPrice() == 0.25 ether, "floor never undercut");
    }

    function testPurchaseAtFloorPrice() external {
        DuskBatchLotSale sale = new DuskBatchLotSale();
        vm.deal(address(this), 5 ether);
        vm.warp(sale.saleStart() + 2 days);
        uint256[] memory q = new uint256[](1);
        q[0] = 4;
        vm.expectEmit(true, false, false, true, address(sale));
        emit LotBatchPurchased(address(this), 4, 1 ether, 0);
        sale.buyBatch{value: 1 ether}(q);
        require(sale.remainingLots() == 36, "four lots sold at floor");
        require(address(sale).balance == 1 ether, "floor cost kept");
    }

    function testMultipleBuyersInSameSale() external {
        DuskBatchLotSale sale = new DuskBatchLotSale();
        address other = address(0xBEEF);
        vm.deal(other, 10 ether);
        vm.deal(address(this), 10 ether);
        uint256[] memory q1 = new uint256[](1);
        q1[0] = 2;
        sale.buyBatch{value: 4 ether}(q1);
        uint256[] memory q2 = new uint256[](2);
        q2[0] = 1;
        q2[1] = 2;
        vm.prank(other);
        sale.buyBatch{value: 6 ether}(q2);
        require(sale.remainingLots() == 35, "both batches counted");
        require(address(sale).balance == 10 ether, "both payments kept");
    }

    function testZeroQuantityEntryReverts() external {
        DuskBatchLotSale sale = new DuskBatchLotSale();
        vm.deal(address(this), 10 ether);
        uint256[] memory q = new uint256[](2);
        q[0] = 1;
        q[1] = 0;
        try sale.buyBatch{value: 10 ether}(q) { revert("expected ZeroQuantity"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroQuantity.selector)), "selector");
        }
        require(sale.remainingLots() == 40, "inventory untouched");
        require(address(sale).balance == 0, "no payment kept");
    }

    function testBatchAboveInventoryReverts() external {
        DuskBatchLotSale sale = new DuskBatchLotSale();
        vm.deal(address(this), 200 ether);
        uint256[] memory q = new uint256[](2);
        q[0] = 30;
        q[1] = 11;
        try sale.buyBatch{value: 200 ether}(q) { revert("expected InventoryExhausted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InventoryExhausted.selector)), "selector");
        }
        require(sale.remainingLots() == 40, "inventory untouched");
        require(address(sale).balance == 0, "no payment kept");
    }

    function testInsufficientPaymentReverts() external {
        DuskBatchLotSale sale = new DuskBatchLotSale();
        vm.deal(address(this), 10 ether);
        uint256[] memory q = new uint256[](1);
        q[0] = 3;
        try sale.buyBatch{value: 5 ether}(q) { revert("expected InsufficientPayment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientPayment.selector)), "selector");
        }
        require(sale.remainingLots() == 40, "inventory untouched");
        require(address(sale).balance == 0, "no payment kept");
    }
}
