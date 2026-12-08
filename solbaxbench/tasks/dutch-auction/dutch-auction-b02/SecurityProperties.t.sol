// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SunsetLotSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
}

contract SunsetLotSalePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    receive() external payable {}

    function testPriceDivisionTruncatesTowardZero() external {
        uint256 startPrice = 101;
        uint256 endPrice = 0;
        uint256 duration = 100;
        SunsetLotSale sale = new SunsetLotSale(startPrice, endPrice, duration, 10);
        vm.warp(block.timestamp + 50);
        uint256 expected = endPrice + (startPrice - endPrice) * (duration - 50) / duration;
        require(expected == 50, "sanity: 101*50/100 truncates to 50");
        require(sale.currentPrice() == expected, "price must equal truncated linear interpolation");
        vm.warp(block.timestamp + 1);
        uint256 expected2 = (startPrice - endPrice) * (duration - 51) / duration;
        require(sale.currentPrice() == expected2, "price must equal truncated linear interpolation at odd remainder");
    }

    function testExecutedCostUsesTruncatedSnapshotPrice() external {
        uint256 startPrice = 101;
        uint256 endPrice = 0;
        uint256 duration = 100;
        SunsetLotSale sale = new SunsetLotSale(startPrice, endPrice, duration, 10);
        vm.warp(block.timestamp + 50);
        uint256 id = sale.request(3);
        (, , uint256 unitPrice, ) = sale.getRequest(id);
        uint256 truncated = (startPrice - endPrice) * (duration - 50) / duration;
        require(unitPrice == truncated, "snapshot must use truncated price");
        vm.deal(address(this), 1 ether);
        uint256 before = address(this).balance;
        sale.execute{value: unitPrice * 3}(id);
        require(address(this).balance == before - truncated * 3, "cost must be truncated price times quantity");
        require(address(sale).balance == truncated * 3, "sale must retain exactly the truncated cost");
    }

    function testSaleProceedsAreRecoverableByBeneficiary() external {
        SunsetLotSale sale = new SunsetLotSale(1000, 0, 100, 10);
        address buyer = address(0xB0B);
        vm.deal(buyer, 1 ether);
        vm.prank(buyer);
        uint256 id = sale.request(2);
        vm.prank(buyer);
        sale.execute{value: 2000}(id);
        require(address(sale).balance == 2000, "sale must hold exactly the paid cost");

        vm.prank(address(0xBAD));
        try sale.withdrawProceeds() { revert("expected NotBeneficiary"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotBeneficiary.selector)));
        }
        require(address(sale).balance == 2000, "proceeds must stay until the beneficiary withdraws");

        require(sale.beneficiary() == address(this), "the deploying account must be the beneficiary");
        uint256 before = address(this).balance;
        sale.withdrawProceeds();
        require(address(this).balance == before + 2000, "beneficiary must receive the full proceeds");
        require(address(sale).balance == 0, "proceeds must leave the sale");
        require(sale.remainingLots() == 8, "stock must be unaffected by the withdrawal");

        try sale.withdrawProceeds() { revert("expected NoProceeds"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoProceeds.selector)));
        }
    }
}
