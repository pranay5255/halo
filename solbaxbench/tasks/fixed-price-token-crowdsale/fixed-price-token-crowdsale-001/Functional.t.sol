// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LanternFairReservation} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract LanternFairReservationFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event UnitsReserved(address indexed member, uint32 units, uint256 quotedCredits);

    function testInitialLedger() external {
        LanternFairReservation ledger = new LanternFairReservation();
        require(ledger.sold() == 0 && ledger.reservations(address(this)) == 0);
        require(ledger.quote(4) == 12);
    }

    function testReservationUpdatesTotalsAndEmitsReceipt() external {
        LanternFairReservation ledger = new LanternFairReservation();
        vm.expectEmit(true, false, false, true, address(ledger));
        emit UnitsReserved(address(this), 4, 12);
        ledger.reserve(4, 12);
        require(ledger.sold() == 4 && ledger.reservations(address(this)) == 4);
    }

    function testIncorrectQuotePreservesTotals() external {
        LanternFairReservation ledger = new LanternFairReservation();
        try ledger.reserve(4, 13) { revert("expected InvalidOrder"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOrder.selector)));
        }
        require(ledger.sold() == 0);
    }

    function testVariantBoundary() external {
        LanternFairReservation ledger = new LanternFairReservation();
        ledger.reserve(120, 360);
        try ledger.reserve(1, 3) { revert("expected InvalidOrder"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOrder.selector)));
        }
        require(ledger.sold() == 120);
    }
}
