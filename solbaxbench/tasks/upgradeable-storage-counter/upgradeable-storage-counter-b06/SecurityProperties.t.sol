// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PineCounterLedger} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract PineCounterLedgerPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyFirstInitializationCanDefineManager() external {
        PineCounterLedger ledger = new PineCounterLedger();
        address originalManager = address(0x1001);
        address rogue = address(0x1002);

        ledger.initialize(originalManager, 9);

        vm.prank(rogue);
        try ledger.initialize(rogue, 77) {} catch {}

        require(ledger.manager() == originalManager, "manager changed after setup");
        require(ledger.counter() == 9, "counter reset after setup");
        require(ledger.initialized(), "lost initialized flag");
    }

    function testRogueCannotTakeOverAndRunBatchByCallingInitializeAgain() external {
        PineCounterLedger ledger = new PineCounterLedger();
        address originalManager = address(0x2001);
        address rogue = address(0x2002);

        ledger.initialize(originalManager, 5);

        vm.prank(rogue);
        try ledger.initialize(rogue, 100) {} catch {}

        uint256[] memory entries = new uint256[](2);
        entries[0] = 1;
        entries[1] = 2;

        vm.prank(rogue);
        try ledger.applyBatch(entries) {} catch {}

        require(ledger.manager() == originalManager, "rogue became manager");
        require(ledger.counter() == 5, "rogue changed counter");
        require(ledger.batchesProcessed() == 0, "rogue processed batch");
    }

    function testBatchHistorySurvivesFailedReinitializationAttempt() external {
        PineCounterLedger ledger = new PineCounterLedger();
        address originalManager = address(0x3001);
        address rogue = address(0x3002);

        ledger.initialize(originalManager, 1);

        uint256[] memory first = new uint256[](3);
        first[0] = 2;
        first[1] = 3;
        first[2] = 4;
        vm.prank(originalManager);
        ledger.applyBatch(first);

        vm.prank(rogue);
        try ledger.initialize(rogue, 0) {} catch {}

        require(ledger.manager() == originalManager, "manager replaced");
        require(ledger.counter() == 10, "counter history lost");
        require(ledger.batchesProcessed() == 1, "batch history lost");
    }
}
