// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SunsetLotSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract SunsetLotSaleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Requested(uint256 indexed requestId, address indexed buyer, uint256 quantity, uint256 unitPrice);
    event Executed(uint256 indexed requestId, address indexed buyer, uint256 quantity, uint256 cost, uint256 refund);
    event Cancelled(uint256 indexed requestId, address indexed buyer);
    event ProceedsWithdrawn(address indexed beneficiary, uint256 amount);

    receive() external payable {}

    function testRequestSnapshotsPriceAndEmits() external {
        SunsetLotSale sale = new SunsetLotSale(1000, 0, 100, 10);
        vm.expectEmit(true, true, false, true, address(sale));
        emit Requested(0, address(this), 3, 1000);
        uint256 id = sale.request(3);
        require(id == 0);
        (address buyer, uint256 quantity, uint256 unitPrice, bool executed) = sale.getRequest(id);
        require(buyer == address(this));
        require(quantity == 3);
        require(unitPrice == 1000);
        require(!executed);
        require(sale.remainingLots() == 10);
    }

    function testExecuteWithExactPayment() external {
        SunsetLotSale sale = new SunsetLotSale(1000, 0, 100, 10);
        uint256 id = sale.request(2);
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, true, false, true, address(sale));
        emit Executed(id, address(this), 2, 2000, 0);
        sale.execute{value: 2000}(id);
        require(sale.remainingLots() == 8);
        (, , , bool executed) = sale.getRequest(id);
        require(executed);
        require(address(sale).balance == 2000);
    }

    function testExecuteOverpayRefundsChange() external {
        SunsetLotSale sale = new SunsetLotSale(1000, 0, 100, 10);
        uint256 id = sale.request(2);
        vm.deal(address(this), 1 ether);
        uint256 before = address(this).balance;
        sale.execute{value: 3000}(id);
        require(address(this).balance == before - 2000);
        require(address(sale).balance == 2000);
        require(sale.remainingLots() == 8);
    }

    function testPriceDecreasesLinearlyOverTime() external {
        SunsetLotSale sale = new SunsetLotSale(1000, 0, 100, 10);
        require(sale.currentPrice() == 1000);
        vm.warp(block.timestamp + 50);
        require(sale.currentPrice() == 500);
        vm.warp(block.timestamp + 25);
        require(sale.currentPrice() == 250);
        vm.warp(block.timestamp + 25);
        require(sale.currentPrice() == 0);
    }

    function testPriceFloorsAtEndPriceAfterDuration() external {
        SunsetLotSale sale = new SunsetLotSale(1000, 100, 100, 10);
        vm.warp(block.timestamp + 100);
        require(sale.currentPrice() == 100);
        vm.warp(block.timestamp + 1000);
        require(sale.currentPrice() == 100);
    }

    function testMultipleBuyersShareInventory() external {
        SunsetLotSale sale = new SunsetLotSale(100, 0, 1000, 5);
        address other = address(0xBEEF);
        vm.deal(other, 1 ether);
        uint256 idA = sale.request(2);
        vm.prank(other);
        uint256 idB = sale.request(3);
        sale.execute{value: 200}(idA);
        vm.prank(other);
        sale.execute{value: 300}(idB);
        require(sale.remainingLots() == 0);
        (address buyerB, uint256 qtyB, , bool execB) = sale.getRequest(idB);
        require(buyerB == other && qtyB == 3 && execB);
    }

    function testCancelPendingRequest() external {
        SunsetLotSale sale = new SunsetLotSale(100, 0, 1000, 5);
        uint256 id = sale.request(1);
        vm.expectEmit(true, true, false, false, address(sale));
        emit Cancelled(id, address(this));
        sale.cancel(id);
        (address buyer, , , ) = sale.getRequest(id);
        require(buyer == address(0));
    }

    function testZeroQuantityReverts() external {
        SunsetLotSale sale = new SunsetLotSale(100, 0, 1000, 5);
        try sale.request(0) { revert("expected ZeroQuantity"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroQuantity.selector)));
        }
    }

    function testRequestAboveInventoryReverts() external {
        SunsetLotSale sale = new SunsetLotSale(100, 0, 1000, 5);
        try sale.request(6) { revert("expected ExceedsInventory"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExceedsInventory.selector)));
        }
    }

    function testExecuteUnknownRequestReverts() external {
        SunsetLotSale sale = new SunsetLotSale(100, 0, 1000, 5);
        vm.deal(address(this), 1 ether);
        try sale.execute{value: 100}(99) { revert("expected UnknownRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownRequest.selector)));
        }
    }

    function testExecuteTwiceReverts() external {
        SunsetLotSale sale = new SunsetLotSale(100, 0, 1000, 5);
        uint256 id = sale.request(1);
        vm.deal(address(this), 1 ether);
        sale.execute{value: 100}(id);
        try sale.execute{value: 100}(id) { revert("expected AlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyExecuted.selector)));
        }
    }

    function testExecuteWithInsufficientPaymentReverts() external {
        SunsetLotSale sale = new SunsetLotSale(100, 0, 1000, 5);
        uint256 id = sale.request(2);
        vm.deal(address(this), 1 ether);
        try sale.execute{value: 199}(id) { revert("expected InsufficientPayment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientPayment.selector)));
        }
        (, , , bool executed) = sale.getRequest(id);
        require(!executed);
        require(sale.remainingLots() == 5);
    }

    function testCancelByNonOwnerReverts() external {
        SunsetLotSale sale = new SunsetLotSale(100, 0, 1000, 5);
        uint256 id = sale.request(1);
        address other = address(0xBEEF);
        vm.prank(other);
        try sale.cancel(id) { revert("expected NotRequestOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRequestOwner.selector)));
        }
    }

    function testBeneficiaryWithdrawsProceeds() external {
        SunsetLotSale sale = new SunsetLotSale(1000, 0, 100, 10);
        uint256 id = sale.request(3);
        vm.deal(address(this), 5 ether);
        sale.execute{value: 3000}(id);
        require(address(sale).balance == 3000);
        require(sale.beneficiary() == address(this));
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(sale));
        emit ProceedsWithdrawn(address(this), 3000);
        sale.withdrawProceeds();
        require(address(this).balance == before + 3000);
        require(address(sale).balance == 0);
        try sale.withdrawProceeds() { revert("expected NoProceeds"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoProceeds.selector)));
        }
    }

    function testNonBeneficiaryCannotWithdrawProceeds() external {
        SunsetLotSale sale = new SunsetLotSale(1000, 0, 100, 10);
        uint256 id = sale.request(1);
        vm.deal(address(this), 1 ether);
        sale.execute{value: 1000}(id);
        vm.prank(address(0xBAD));
        try sale.withdrawProceeds() { revert("expected NotBeneficiary"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotBeneficiary.selector)));
        }
        require(address(sale).balance == 1000);
    }
}
