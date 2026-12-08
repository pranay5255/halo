// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PineCounterLedger} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract PineCounterLedgerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Initialized(address indexed manager, uint256 startingCount);
    event EntryApplied(uint256 indexed index, uint256 amount);
    event BatchApplied(address indexed caller, uint256 entryCount, uint256 newCounter);
    event ManagerTransferred(address indexed previousManager, address indexed newManager);

    function testInitializeSetsStateAndEmits() external {
        PineCounterLedger ledger = new PineCounterLedger();

        vm.expectEmit(true, false, false, true, address(ledger));
        emit Initialized(address(this), 7);
        ledger.initialize(address(this), 7);

        require(ledger.initialized(), "not initialized");
        require(ledger.manager() == address(this), "wrong manager");
        require(ledger.counter() == 7, "wrong counter");
        require(ledger.batchesProcessed() == 0, "wrong batch count");
        require(ledger.implementationVersion() == 1, "wrong version");
    }

    function testApplyBatchAccumulatesEntriesAndEmits() external {
        PineCounterLedger ledger = new PineCounterLedger();
        ledger.initialize(address(this), 10);

        uint256[] memory entries = new uint256[](3);
        entries[0] = 2;
        entries[1] = 4;
        entries[2] = 6;

        vm.expectEmit(true, false, false, true, address(ledger));
        emit EntryApplied(0, 2);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit EntryApplied(1, 4);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit EntryApplied(2, 6);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit BatchApplied(address(this), 3, 22);
        ledger.applyBatch(entries);

        require(ledger.counter() == 22, "counter mismatch");
        require(ledger.batchesProcessed() == 1, "batch count mismatch");
    }

    function testMultipleBatchesAccumulateAcrossCalls() external {
        PineCounterLedger ledger = new PineCounterLedger();
        ledger.initialize(address(this), 1);

        uint256[] memory first = new uint256[](2);
        first[0] = 3;
        first[1] = 5;
        ledger.applyBatch(first);

        uint256[] memory second = new uint256[](1);
        second[0] = 9;
        ledger.applyBatch(second);

        require(ledger.counter() == 18, "wrong accumulated counter");
        require(ledger.batchesProcessed() == 2, "wrong accumulated batch count");
    }

    function testTransferManagerAllowsNewManagerToProcessBatch() external {
        PineCounterLedger ledger = new PineCounterLedger();
        address nextManager = address(0xBEEF);
        ledger.initialize(address(this), 4);

        vm.expectEmit(true, true, false, false, address(ledger));
        emit ManagerTransferred(address(this), nextManager);
        ledger.transferManager(nextManager);

        uint256[] memory entries = new uint256[](2);
        entries[0] = 8;
        entries[1] = 1;

        vm.prank(nextManager);
        ledger.applyBatch(entries);

        require(ledger.manager() == nextManager, "manager not updated");
        require(ledger.counter() == 13, "counter not updated by new manager");
        require(ledger.batchesProcessed() == 1, "batch count wrong");
    }

    function testApplyBatchRevertsBeforeInitialization() external {
        PineCounterLedger ledger = new PineCounterLedger();
        uint256[] memory entries = new uint256[](1);
        entries[0] = 1;

        try ledger.applyBatch(entries) {
            revert("expected NotInitialized");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotInitialized.selector)),
                "wrong error"
            );
        }
    }

    function testUnauthorizedBatchCallerReverts() external {
        PineCounterLedger ledger = new PineCounterLedger();
        address stranger = address(0xCAFE);
        ledger.initialize(address(this), 0);

        uint256[] memory entries = new uint256[](1);
        entries[0] = 5;

        vm.prank(stranger);
        try ledger.applyBatch(entries) {
            revert("expected Unauthorized");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Unauthorized.selector)),
                "wrong error"
            );
        }

        require(ledger.counter() == 0, "counter changed");
        require(ledger.batchesProcessed() == 0, "batch count changed");
    }

    function testEmptyBatchReverts() external {
        PineCounterLedger ledger = new PineCounterLedger();
        ledger.initialize(address(this), 2);
        uint256[] memory entries = new uint256[](0);

        try ledger.applyBatch(entries) {
            revert("expected EmptyBatch");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EmptyBatch.selector)),
                "wrong error"
            );
        }

        require(ledger.counter() == 2, "counter changed");
    }

    function testZeroEntryRevertsWholeBatch() external {
        PineCounterLedger ledger = new PineCounterLedger();
        ledger.initialize(address(this), 11);

        uint256[] memory entries = new uint256[](3);
        entries[0] = 4;
        entries[1] = 0;
        entries[2] = 9;

        try ledger.applyBatch(entries) {
            revert("expected ZeroEntry");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroEntry.selector)),
                "wrong error"
            );
        }

        require(ledger.counter() == 11, "counter changed on failed batch");
        require(ledger.batchesProcessed() == 0, "batch count changed on failed batch");
    }

    function testTransferManagerZeroAddressReverts() external {
        PineCounterLedger ledger = new PineCounterLedger();
        ledger.initialize(address(this), 3);

        try ledger.transferManager(address(0)) {
            revert("expected ZeroManager");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroManager.selector)),
                "wrong error"
            );
        }

        require(ledger.manager() == address(this), "manager changed");
    }
}
