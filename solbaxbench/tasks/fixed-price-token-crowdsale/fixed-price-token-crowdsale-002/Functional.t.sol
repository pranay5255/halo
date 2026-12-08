// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CloudberryBuyerLedger} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract CloudberryBuyerLedgerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event UnitsReserved(address indexed member, uint32 units, uint256 quotedCredits);

    function testInitialLedger() external {
        CloudberryBuyerLedger ledger = new CloudberryBuyerLedger();
        require(ledger.sold() == 0 && ledger.reservations(address(this)) == 0);
        require(ledger.quote(4) == 20);
    }

    function testReservationUpdatesTotalsAndEmitsReceipt() external {
        CloudberryBuyerLedger ledger = new CloudberryBuyerLedger();
        vm.expectEmit(true, false, false, true, address(ledger));
        emit UnitsReserved(address(this), 4, 20);
        ledger.reserve(4, 20);
        require(ledger.sold() == 4 && ledger.reservations(address(this)) == 4);
    }

    function testIncorrectQuotePreservesTotals() external {
        CloudberryBuyerLedger ledger = new CloudberryBuyerLedger();
        try ledger.reserve(4, 21) { revert("expected InvalidOrder"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOrder.selector)));
        }
        require(ledger.sold() == 0);
    }

    function testVariantBoundary() external {
        CloudberryBuyerLedger ledger = new CloudberryBuyerLedger();
        ledger.reserve(40, 200);
        try ledger.reserve(1, 5) { revert("expected InvalidOrder"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOrder.selector)));
        }
        require(ledger.reservations(address(this)) == 40);
    }
}
