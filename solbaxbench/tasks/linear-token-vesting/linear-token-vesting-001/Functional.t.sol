// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {GardenGrantLedger} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract GardenGrantLedgerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event CreditsReleased(uint256 month, uint256 amount);

    function testSetupAndMonthZero() external {
        GardenGrantLedger ledger = new GardenGrantLedger(120);
        require(ledger.registrar() == address(this) && ledger.allocation() == 120);
        require(ledger.vestedAt(0) == 0 && ledger.releaseAt(0) == 0 && ledger.released() == 0);
    }

    function testRegistrarReleasesAtMonthSix() external {
        GardenGrantLedger ledger = new GardenGrantLedger(120);
        vm.expectEmit(false, false, false, true, address(ledger));
        emit CreditsReleased(6, 60);
        require(ledger.releaseAt(6) == 60 && ledger.released() == 60);
    }

    function testRepeatedReportingDoesNotReleaseExtraCredits() external {
        GardenGrantLedger ledger = new GardenGrantLedger(120);
        require(ledger.releaseAt(1) == 10);
        require(ledger.releaseAt(1) == 0 && ledger.released() == 10);
    }

    function testReleaseCapsAtAllocation() external {
        GardenGrantLedger ledger = new GardenGrantLedger(120);
        require(ledger.vestedAt(99) == 120 && ledger.releaseAt(99) == 120);
        require(ledger.releaseAt(100) == 0 && ledger.released() == 120);
    }
}
