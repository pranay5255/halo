// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FestivalTicketSettlement} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract FestivalTicketSettlementFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event FillRecorded(uint8 indexed orderId, uint32 quantity, uint256 cost);

    function testOwnerOpensOrder() external {
        FestivalTicketSettlement ledger = new FestivalTicketSettlement();
        ledger.open(0, 20, 3);
        require(ledger.remaining(0) == 20);
    }

    function testFirstPartialFillDebitsCreditsAndEmits() external {
        FestivalTicketSettlement ledger = new FestivalTicketSettlement();
        ledger.open(0, 20, 3);
        ledger.deposit(100);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit FillRecorded(0, 4, 12);
        ledger.fill(0, 4);
        require(ledger.credits(address(this)) == 88 && ledger.proceeds(0) == 12 && ledger.remaining(0) == 16);
    }

    function testExcessQuantityLeavesOrderUnchanged() external {
        FestivalTicketSettlement ledger = new FestivalTicketSettlement();
        ledger.open(0, 20, 3);
        ledger.deposit(100);
        try ledger.fill(0, 21) { revert("expected InvalidFill"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidFill.selector)));
        }
        require(ledger.remaining(0) == 20);
    }

    function testOwnerCancelsUnfilledOrder() external {
        FestivalTicketSettlement ledger = new FestivalTicketSettlement();
        ledger.open(0, 20, 3);
        require(ledger.cancel(0) == 20 && ledger.remaining(0) == 0);
    }
}
