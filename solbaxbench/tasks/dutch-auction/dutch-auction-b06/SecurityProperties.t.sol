// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {DuskBatchLotSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function warp(uint256 newTimestamp) external;
}

contract DuskBatchLotSalePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    receive() external payable {}

    function testBatchSumAboveInventoryMustRevert() external {
        DuskBatchLotSale sale = new DuskBatchLotSale();
        vm.deal(address(this), 200 ether);
        uint256[] memory q = new uint256[](2);
        q[0] = 2 ** 63;
        q[1] = 2 ** 63 + 40;
        try sale.buyBatch{value: 200 ether}(q) { revert("expected InventoryExhausted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InventoryExhausted.selector)), "wrong error");
        }
        require(sale.remainingLots() == 40, "inventory changed on oversized batch");
        require(address(sale).balance == 0, "payment kept on failed batch");
    }

    function testInventoryAccountingMatchesSummedQuantities() external {
        DuskBatchLotSale sale = new DuskBatchLotSale();
        vm.deal(address(this), 100 ether);
        uint256[] memory q = new uint256[](3);
        q[0] = 5;
        q[1] = 7;
        q[2] = 8;
        sale.buyBatch{value: 40 ether}(q);
        require(sale.remainingLots() == 20, "remaining must equal inventory minus batch sum");
        require(address(sale).balance == 40 ether, "held balance must equal batch cost");
    }

    function testFloorPricePurchaseNeverUndercutsFloor() external {
        DuskBatchLotSale sale = new DuskBatchLotSale();
        vm.deal(address(this), 10 ether);
        vm.warp(sale.saleStart() + 30 days);
        require(sale.currentPrice() == 0.25 ether, "floor price");
        uint256[] memory q = new uint256[](2);
        q[0] = 6;
        q[1] = 4;
        sale.buyBatch{value: 2.5 ether}(q);
        require(sale.remainingLots() == 30, "ten lots sold at floor");
        require(address(sale).balance == 2.5 ether, "floor cost kept");
        require(sale.currentPrice() == 0.25 ether, "price stays at floor");
    }
}
