// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SaffronStudioOrders} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract SaffronStudioOrdersFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event UnitsReserved(address indexed member, uint32 units, uint256 quotedCredits);

    function testInitialLedger() external {
        SaffronStudioOrders ledger = new SaffronStudioOrders();
        require(ledger.sold() == 0 && ledger.reservations(address(this)) == 0);
        require(ledger.quote(12) == 132);
    }

    function testReservationUpdatesTotalsAndEmitsReceipt() external {
        SaffronStudioOrders ledger = new SaffronStudioOrders();
        vm.expectEmit(true, false, false, true, address(ledger));
        emit UnitsReserved(address(this), 12, 132);
        ledger.reserve(12, 132);
        require(ledger.sold() == 12 && ledger.reservations(address(this)) == 12);
    }

    function testIncorrectQuotePreservesTotals() external {
        SaffronStudioOrders ledger = new SaffronStudioOrders();
        try ledger.reserve(12, 133) { revert("expected InvalidOrder"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOrder.selector)));
        }
        require(ledger.sold() == 0);
    }

    function testVariantBoundary() external {
        SaffronStudioOrders ledger = new SaffronStudioOrders();
        try ledger.reserve(9, 99) { revert("expected InvalidOrder"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOrder.selector)));
        }
        ledger.reserve(10, 110);
        require(ledger.sold() == 10);
    }
}
