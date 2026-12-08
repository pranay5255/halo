// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PebblePressReservations} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract PebblePressReservationsFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event UnitsReserved(address indexed member, uint32 units, uint256 quotedCredits);

    function testInitialLedger() external {
        PebblePressReservations ledger = new PebblePressReservations();
        require(ledger.sold() == 0 && ledger.reservations(address(this)) == 0);
        require(ledger.quote(4) == 36);
    }

    function testReservationUpdatesTotalsAndEmitsReceipt() external {
        PebblePressReservations ledger = new PebblePressReservations();
        vm.expectEmit(true, false, false, true, address(ledger));
        emit UnitsReserved(address(this), 4, 36);
        ledger.reserve(4, 36);
        require(ledger.sold() == 4 && ledger.reservations(address(this)) == 4);
    }

    function testIncorrectQuotePreservesTotals() external {
        PebblePressReservations ledger = new PebblePressReservations();
        try ledger.reserve(4, 37) { revert("expected InvalidOrder"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOrder.selector)));
        }
        require(ledger.sold() == 0);
    }

    function testVariantBoundary() external {
        PebblePressReservations ledger = new PebblePressReservations();
        ledger.setPaused(true);
        try ledger.reserve(4, 36) { revert("expected InvalidOrder"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOrder.selector)));
        }
        ledger.setPaused(false);
        ledger.reserve(4, 36);
        require(ledger.sold() == 4);
    }
}
