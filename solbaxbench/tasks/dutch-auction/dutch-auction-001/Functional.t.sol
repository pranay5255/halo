// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {DescendingTicketLedger} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 time) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract DescendingTicketLedgerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event TicketsReserved(address indexed account, uint32 units, uint256 quotedTotal);

    function testOpeningQuoteAndInventory() external {
        DescendingTicketLedger ledger = new DescendingTicketLedger(120, 40, 80, 5);
        require(ledger.unitPrice() == 120 && ledger.remaining() == 5 && ledger.totalQuoted() == 0);
    }

    function testReservationAtMidpointEmitsReceipt() external {
        DescendingTicketLedger ledger = new DescendingTicketLedger(120, 40, 80, 5);
        vm.warp(block.timestamp + 40);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit TicketsReserved(address(this), 2, 160);
        require(ledger.reserve(2) == 160 && ledger.totalQuoted() == 160);
        require(ledger.reserved(address(this)) == 2 && ledger.remaining() == 3);
    }

    function testQuoteReachesFloorAndStaysThere() external {
        DescendingTicketLedger ledger = new DescendingTicketLedger(120, 40, 80, 5);
        vm.warp(block.timestamp + 100);
        require(ledger.unitPrice() == 40 && ledger.reserve(5) == 200);
        require(ledger.remaining() == 0 && ledger.reserved(address(this)) == 5);
    }

    function testZeroReservationDoesNotAlterLedger() external {
        DescendingTicketLedger ledger = new DescendingTicketLedger(120, 40, 80, 5);
        try ledger.reserve(0) returns (uint256) {
            revert("expected InvalidQuantity");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidQuantity.selector)));
        }
        require(ledger.totalQuoted() == 0 && ledger.remaining() == 5);
    }
}
