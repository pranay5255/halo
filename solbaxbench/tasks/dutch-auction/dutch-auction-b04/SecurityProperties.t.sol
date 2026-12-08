// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {CinderVeilLotSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function warp(uint256 newTimestamp) external;
}

contract ReentrantBuyerAttacker {
    CinderVeilLotSale private immutable sale;
    uint256 private orderId;
    bool private entered;

    constructor(CinderVeilLotSale sale_) {
        sale = sale_;
    }

    function buyWithOwnFunds() external {
        orderId = sale.requestPurchase{value: address(this).balance}();
    }

    function strike() external {
        sale.executePurchase(orderId);
    }

    receive() external payable {
        if (!entered) {
            entered = true;
            try sale.executePurchase(orderId) {} catch {}
        }
    }
}

contract CinderVeilLotSalePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testReentrantExecutionCannotDoubleCountLot() external {
        CinderVeilLotSale sale = new CinderVeilLotSale();
        ReentrantBuyerAttacker attacker = new ReentrantBuyerAttacker(sale);
        vm.deal(address(attacker), 10 ether);
        attacker.buyWithOwnFunds();
        vm.warp(block.timestamp + sale.LOCK_DELAY() + 1);
        attacker.strike();
        require(sale.soldLots() == 1, "lot counted more than once");
    }

    function testReentrantExecutionCannotExtractDoubleRefund() external {
        CinderVeilLotSale sale = new CinderVeilLotSale();
        ReentrantBuyerAttacker attacker = new ReentrantBuyerAttacker(sale);
        vm.deal(address(attacker), 10 ether);
        attacker.buyWithOwnFunds();
        vm.warp(block.timestamp + sale.LOCK_DELAY() + 1);
        uint256 finalPrice = sale.currentPrice();
        uint256 refund = 10 ether - finalPrice;
        require(refund > 0);
        attacker.strike();
        require(address(attacker).balance <= refund, "refund paid more than once");
        require(address(sale).balance == finalPrice, "sale insolvent");
    }
}
