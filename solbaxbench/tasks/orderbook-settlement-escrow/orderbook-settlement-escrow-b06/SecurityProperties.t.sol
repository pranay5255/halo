// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RowanOrderEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract MakerSellerAttacker {
    RowanOrderEscrow private immutable escrow;
    uint256 private orderId;
    bool private cancelled;

    constructor(RowanOrderEscrow escrow_) {
        escrow = escrow_;
    }

    function openSelfOrder() external payable {
        orderId = escrow.openOrder{value: msg.value}(2, 1 ether);
    }

    function triggerSingleFill() external {
        uint256[] memory ids = new uint256[](1);
        uint128[] memory fills = new uint128[](1);
        address payable[] memory sellers = new address payable[](1);
        ids[0] = orderId;
        fills[0] = 1;
        sellers[0] = payable(address(this));
        escrow.batchSettle(ids, fills, sellers);
    }

    function orderState()
        external
        view
        returns (address maker, uint256 unitPriceWei, uint128 remainingUnits, uint256 remainingEscrow, bool isOpen)
    {
        return escrow.getOrder(orderId);
    }

    receive() external payable {
        if (!cancelled) {
            cancelled = true;
            escrow.cancelOrder(orderId);
        }
    }
}

contract RowanOrderEscrowPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testMakerCallbackCannotCollectMoreThanOrderEscrow() external {
        RowanOrderEscrow escrow = new RowanOrderEscrow();
        MakerSellerAttacker helper = new MakerSellerAttacker(escrow);
        vm.deal(address(this), 2 ether);

        uint256 beforeHelper = address(helper).balance;
        helper.openSelfOrder{value: 2 ether}();

        bool ok;
        try helper.triggerSingleFill() {
            ok = true;
        } catch {
            ok = false;
        }
        require(ok, "settle flow should complete");

        (, , uint128 remainingUnits, uint256 remainingEscrow, bool isOpen) = helper.orderState();
        require(!isOpen, "order should be closed");
        require(remainingUnits == 0, "no units left");
        require(remainingEscrow == 0, "no escrow left");
        require(address(escrow).balance == 0, "escrow should be empty");
        require(address(helper).balance == beforeHelper + 2 ether, "collected beyond order escrow");
    }
}
