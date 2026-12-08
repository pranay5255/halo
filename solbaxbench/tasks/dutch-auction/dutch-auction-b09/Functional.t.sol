// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {UmberShareLotSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract UmberShareLotSaleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Purchased(address indexed buyer, uint256 ethSpent, uint64 sharesMinted, uint256 rate);
    event Refunded(address indexed buyer, uint256 amount);

    receive() external payable {}

    function _deploy() internal returns (UmberShareLotSale) {
        return new UmberShareLotSale(1e18, 3e18, 1000, 1000);
    }

    function testBuyAtStartMintsSharesAndEmits() external {
        UmberShareLotSale sale = _deploy();
        vm.deal(address(this), 1 ether);
        vm.expectEmit(true, false, false, true, address(sale));
        emit Purchased(address(this), 10, 10, 1e18);
        sale.buy{value: 10}();
        require(sale.sharesOf(address(this)) == 10);
        require(sale.remainingShares() == 990);
        require(sale.totalShares() == 1000);
        require(address(sale).balance == 10);
    }

    function testConversionRateInterpolatesLinearly() external {
        UmberShareLotSale sale = _deploy();
        require(sale.conversionRate() == 1e18);
        vm.warp(block.timestamp + 500);
        require(sale.conversionRate() == 2e18);
        require(sale.isActive());
    }

    function testConversionRateCapsAtEndAndSaleCloses() external {
        UmberShareLotSale sale = _deploy();
        uint256 end = sale.saleEnd();
        vm.warp(end);
        require(sale.conversionRate() == 3e18);
        vm.warp(end + 5000);
        require(sale.conversionRate() == 3e18);
        require(!sale.isActive());
    }

    function testSaleEndExposed() external {
        UmberShareLotSale sale = _deploy();
        require(sale.saleEnd() == block.timestamp + 1000);
    }

    function testBuyAfterSaleEndRevertsWithSaleInactive() external {
        UmberShareLotSale sale = _deploy();
        vm.deal(address(this), 1 ether);
        vm.warp(block.timestamp + 1001);
        try sale.buy{value: 1 ether}() { revert("expected SaleInactive"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SaleInactive.selector)));
        }
        require(sale.remainingShares() == 1000);
        require(sale.sharesOf(address(this)) == 0);
    }

    function testZeroValueBuyRevertsWithZeroAmount() external {
        UmberShareLotSale sale = _deploy();
        vm.deal(address(this), 1 ether);
        try sale.buy{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(sale.remainingShares() == 1000);
        require(address(sale).balance == 0);
    }

    function testBuyBeyondInventoryCapsMintedAndRefundsExcess() external {
        UmberShareLotSale sale = _deploy();
        vm.deal(address(this), 1 ether);
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(sale));
        emit Purchased(address(this), 1000, 1000, 1e18);
        sale.buy{value: 2000}();
        require(sale.remainingShares() == 0);
        require(sale.sharesOf(address(this)) == 1000);
        require(address(this).balance == before - 1000);
        require(address(sale).balance == 1000);
    }

    function testRefundEventEmittedOnCappedBuy() external {
        UmberShareLotSale sale = _deploy();
        vm.deal(address(this), 1 ether);
        vm.expectEmit(true, false, false, true, address(sale));
        emit Refunded(address(this), 1500);
        sale.buy{value: 2500}();
        require(sale.sharesOf(address(this)) == 1000);
        require(sale.remainingShares() == 0);
    }

    function testMultipleBuyersTrackedSeparately() external {
        UmberShareLotSale sale = _deploy();
        address other = address(0xBEEF);
        vm.deal(address(this), 1 ether);
        vm.deal(other, 1 ether);
        sale.buy{value: 10}();
        vm.prank(other);
        sale.buy{value: 25}();
        require(sale.sharesOf(address(this)) == 10);
        require(sale.sharesOf(other) == 25);
        require(sale.remainingShares() == 965);
        require(address(sale).balance == 35);
    }

    function testAccumulatedBuysAddUpForSameBuyer() external {
        UmberShareLotSale sale = _deploy();
        vm.deal(address(this), 1 ether);
        sale.buy{value: 7}();
        sale.buy{value: 13}();
        require(sale.sharesOf(address(this)) == 20);
        require(sale.remainingShares() == 980);
    }
}
