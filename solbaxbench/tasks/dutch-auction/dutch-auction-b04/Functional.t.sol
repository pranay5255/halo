// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CinderVeilLotSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract CinderVeilLotSaleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event PurchaseRequested(uint256 indexed orderId, address indexed buyer, uint256 amountPaid, uint256 unlockTime, uint256 priceAtRequest);
    event PurchaseExecuted(uint256 indexed orderId, address indexed buyer, uint256 finalPrice, uint256 refund);
    event PurchaseCancelled(uint256 indexed orderId, address indexed buyer, uint256 refund);

    receive() external payable {}

    function testRequestPurchaseStoresOrderAndEmits() external {
        CinderVeilLotSale sale = new CinderVeilLotSale();
        vm.deal(address(this), 20 ether);
        require(sale.currentPrice() == 10 ether, "start price");
        uint256 unlock = block.timestamp + sale.LOCK_DELAY();
        vm.expectEmit(true, true, false, true, address(sale));
        emit PurchaseRequested(0, address(this), 10 ether, unlock, 10 ether);
        uint256 id = sale.requestPurchase{value: 10 ether}();
        require(id == 0);
        require(sale.nextOrderId() == 1);
        require(sale.soldLots() == 0);
        (address buyer, uint256 paid, uint256 unlockTime, bool executed, bool cancelled) = sale.getOrder(0);
        require(buyer == address(this));
        require(paid == 10 ether);
        require(unlockTime == unlock);
        require(!executed && !cancelled);
        require(address(sale).balance == 10 ether);
    }

    function testPriceDecreasesLinearlyOverTime() external {
        CinderVeilLotSale sale = new CinderVeilLotSale();
        require(sale.currentPrice() == sale.START_PRICE());
        vm.warp(block.timestamp + sale.SALE_DURATION() / 2);
        require(sale.currentPrice() == 6 ether, "halfway price");
        vm.warp(block.timestamp + sale.SALE_DURATION());
        require(sale.currentPrice() == sale.END_PRICE(), "end price");
        vm.warp(block.timestamp + 100);
        require(sale.currentPrice() == sale.END_PRICE(), "floor price holds");
    }

    function testExecuteAfterUnlockRefundsExcessAndEmits() external {
        CinderVeilLotSale sale = new CinderVeilLotSale();
        vm.deal(address(this), 20 ether);
        uint256 id = sale.requestPurchase{value: 10 ether}();
        vm.warp(block.timestamp + sale.LOCK_DELAY() + 1);
        uint256 finalPrice = sale.currentPrice();
        uint256 refund = 10 ether - finalPrice;
        require(refund > 0);
        uint256 balBefore = address(this).balance;
        vm.expectEmit(true, true, false, true, address(sale));
        emit PurchaseExecuted(id, address(this), finalPrice, refund);
        sale.executePurchase(id);
        require(sale.soldLots() == 1);
        require(address(this).balance == balBefore + refund);
        (, , , bool executed, bool cancelled) = sale.getOrder(id);
        require(executed && !cancelled);
    }

    function testCancelBeforeUnlockRefundsFullAmount() external {
        CinderVeilLotSale sale = new CinderVeilLotSale();
        vm.deal(address(this), 20 ether);
        uint256 id = sale.requestPurchase{value: 10 ether}();
        uint256 balBefore = address(this).balance;
        vm.expectEmit(true, true, false, true, address(sale));
        emit PurchaseCancelled(id, address(this), 10 ether);
        sale.cancelPurchase(id);
        require(address(this).balance == balBefore + 10 ether);
        require(sale.soldLots() == 0);
        (, , , bool executed, bool cancelled) = sale.getOrder(id);
        require(!executed && cancelled);
    }

    function testMultipleBuyersTrackedSeparately() external {
        CinderVeilLotSale sale = new CinderVeilLotSale();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(address(this), 10 ether);
        vm.deal(alice, 10 ether);
        vm.deal(bob, 10 ether);
        uint256 id0 = sale.requestPurchase{value: 10 ether}();
        vm.prank(alice);
        uint256 id1 = sale.requestPurchase{value: 10 ether}();
        vm.prank(bob);
        uint256 id2 = sale.requestPurchase{value: 10 ether}();
        require(id0 == 0 && id1 == 1 && id2 == 2);
        require(sale.nextOrderId() == 3);
        (address b0, , , , ) = sale.getOrder(0);
        (address b1, , , , ) = sale.getOrder(1);
        (address b2, , , , ) = sale.getOrder(2);
        require(b0 == address(this) && b1 == alice && b2 == bob);
        require(address(sale).balance == 30 ether);
    }

    function testInsufficientPaymentReverts() external {
        CinderVeilLotSale sale = new CinderVeilLotSale();
        vm.deal(address(this), 5 ether);
        try sale.requestPurchase{value: 5 ether}() { revert("expected InsufficientPayment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientPayment.selector)));
        }
        require(sale.nextOrderId() == 0);
        require(address(sale).balance == 0);
    }

    function testExecuteBeforeUnlockReverts() external {
        CinderVeilLotSale sale = new CinderVeilLotSale();
        vm.deal(address(this), 10 ether);
        uint256 id = sale.requestPurchase{value: 10 ether}();
        try sale.executePurchase(id) { revert("expected OrderLocked"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OrderLocked.selector)));
        }
        require(sale.soldLots() == 0);
    }

    function testCancelAfterUnlockReverts() external {
        CinderVeilLotSale sale = new CinderVeilLotSale();
        vm.deal(address(this), 10 ether);
        uint256 id = sale.requestPurchase{value: 10 ether}();
        vm.warp(block.timestamp + sale.LOCK_DELAY() + 1);
        try sale.cancelPurchase(id) { revert("expected OrderLocked"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OrderLocked.selector)));
        }
    }

    function testUnknownOrderReverts() external {
        CinderVeilLotSale sale = new CinderVeilLotSale();
        try sale.executePurchase(99) { revert("expected OrderNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OrderNotFound.selector)));
        }
        try sale.cancelPurchase(99) { revert("expected OrderNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OrderNotFound.selector)));
        }
    }

    function testDoubleExecuteRevertsAndCountsOnce() external {
        CinderVeilLotSale sale = new CinderVeilLotSale();
        vm.deal(address(this), 20 ether);
        uint256 id = sale.requestPurchase{value: 10 ether}();
        vm.warp(block.timestamp + sale.LOCK_DELAY() + 1);
        sale.executePurchase(id);
        try sale.executePurchase(id) { revert("expected OrderAlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OrderAlreadyExecuted.selector)));
        }
        require(sale.soldLots() == 1);
    }

    function testSoldOutAfterFiveExecutedLots() external {
        CinderVeilLotSale sale = new CinderVeilLotSale();
        address[5] memory buyers = [address(0x101), address(0x102), address(0x103), address(0x104), address(0x105)];
        for (uint256 i = 0; i < 5; i++) {
            vm.deal(buyers[i], 10 ether);
            vm.prank(buyers[i]);
            sale.requestPurchase{value: 10 ether}();
        }
        vm.warp(block.timestamp + sale.LOCK_DELAY() + 1);
        for (uint256 i = 0; i < 5; i++) {
            vm.prank(buyers[i]);
            sale.executePurchase(i);
        }
        require(sale.soldLots() == sale.MAX_LOTS());
        address late = address(0x106);
        vm.deal(late, 10 ether);
        vm.prank(late);
        try sale.requestPurchase{value: 10 ether}() { revert("expected SoldOut"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SoldOut.selector)));
        }
    }
}
