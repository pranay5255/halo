// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MoonkiteWindowLedger} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract MoonkiteWindowLedgerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event UnitsReserved(address indexed member, uint32 units, uint256 quotedCredits);

    function testInitialLedger() external {
        MoonkiteWindowLedger ledger = new MoonkiteWindowLedger();
        require(ledger.sold() == 0 && ledger.reservations(address(this)) == 0);
        require(ledger.quote(4) == 28);
    }

    function testReservationUpdatesTotalsAndEmitsReceipt() external {
        MoonkiteWindowLedger ledger = new MoonkiteWindowLedger();
        vm.warp(block.timestamp + 60);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit UnitsReserved(address(this), 4, 28);
        ledger.reserve(4, 28);
        require(ledger.sold() == 4 && ledger.reservations(address(this)) == 4);
    }

    function testIncorrectQuotePreservesTotals() external {
        MoonkiteWindowLedger ledger = new MoonkiteWindowLedger();
        vm.warp(block.timestamp + 60);
        try ledger.reserve(4, 29) { revert("expected InvalidOrder"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOrder.selector)));
        }
        require(ledger.sold() == 0);
    }

    function testVariantBoundary() external {
        MoonkiteWindowLedger ledger = new MoonkiteWindowLedger();
        try ledger.reserve(4, 28) { revert("expected InvalidOrder"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOrder.selector)));
        }
        vm.warp(block.timestamp + 120);
        try ledger.reserve(4, 28) { revert("expected InvalidOrder"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOrder.selector)));
        }
        require(ledger.sold() == 0);
    }
}
