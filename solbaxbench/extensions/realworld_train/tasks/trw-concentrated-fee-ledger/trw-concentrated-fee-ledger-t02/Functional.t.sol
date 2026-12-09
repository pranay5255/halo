// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MarlinRangeFeeLedger} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MarlinRangeFeeLedgerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant Q = 2 ** 96;

    event RangeCreated(uint256 indexed rangeId, uint128 liquidity);
    event FeesAccrued(uint256 indexed rangeId, uint256 growth, uint64 cursor);
    event PositionOpened(uint256 indexed positionId, uint256 indexed rangeId, uint128 liquidity);
    event SettlementRequested(uint256 indexed positionId, uint128 insideSnapshot);
    event FeesSettled(uint256 indexed positionId, uint256 fees);
    event FeesCollected(uint256 indexed positionId, address indexed account, uint256 amount);

    function testCreateRangeAndGrow() external {
        MarlinRangeFeeLedger ledger = new MarlinRangeFeeLedger();
        vm.expectEmit(true, false, false, true, address(ledger));
        emit RangeCreated(1, 1e18);
        ledger.createRange(1, 1e18);
        require(ledger.rangeLiquidity(1) == 1e18);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit FeesAccrued(1, Q, 1);
        ledger.grow(1, 1e18);
        require(ledger.feeGrowthGlobal() == Q);
        require(ledger.feeGrowthInsideOf(1) == Q);
        require(ledger.tickCursor() == 1);
    }

    function testOpenPositionRecordsCheckpoint() external {
        MarlinRangeFeeLedger ledger = new MarlinRangeFeeLedger();
        ledger.createRange(1, 1e18);
        ledger.grow(1, 1e18);
        vm.expectEmit(true, true, false, true, address(ledger));
        emit PositionOpened(7, 1, 5e17);
        ledger.openPosition(7, 1, 5e17);
        require(ledger.positionLiquidity(7) == 5e17);
        require(ledger.positionCheckpoint(7) == Q);
        require(ledger.tokensOwedOf(7) == 0);
    }

    function testRequestThenSettleCreditsFees() external {
        MarlinRangeFeeLedger ledger = new MarlinRangeFeeLedger();
        ledger.createRange(1, 1e18);
        ledger.openPosition(7, 1, 1e18);
        ledger.grow(1, 2e18);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit SettlementRequested(7, uint128(2 * Q));
        ledger.requestSettle(7);
        (, , bool active) = ledger.pendingOf(7);
        require(active);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit FeesSettled(7, 2e18);
        ledger.executeSettle(7);
        require(ledger.tokensOwedOf(7) == 2e18);
        require(ledger.positionCheckpoint(7) == 2 * Q);
        (, , bool activeAfter) = ledger.pendingOf(7);
        require(!activeAfter);
    }

    function testCollectMovesFeesToOwner() external {
        MarlinRangeFeeLedger ledger = new MarlinRangeFeeLedger();
        address owner = address(0xA11CE);
        ledger.createRange(1, 1e18);
        vm.prank(owner);
        ledger.openPosition(7, 1, 1e18);
        ledger.grow(1, 3e18);
        ledger.requestSettle(7);
        ledger.executeSettle(7);
        vm.expectEmit(true, true, false, true, address(ledger));
        emit FeesCollected(7, owner, 3e18);
        vm.prank(owner);
        ledger.collect(7);
        require(ledger.balanceCollected(owner) == 3e18);
        require(ledger.tokensOwedOf(7) == 0);
    }

    function testSecondSettleWithoutAccrualAddsZero() external {
        MarlinRangeFeeLedger ledger = new MarlinRangeFeeLedger();
        ledger.createRange(1, 1e18);
        ledger.openPosition(7, 1, 1e18);
        ledger.grow(1, 1e18);
        ledger.requestSettle(7);
        ledger.executeSettle(7);
        ledger.requestSettle(7);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit FeesSettled(7, 0);
        ledger.executeSettle(7);
        require(ledger.tokensOwedOf(7) == 1e18);
    }

    function testCreateRangeReverts() external {
        MarlinRangeFeeLedger ledger = new MarlinRangeFeeLedger();
        try ledger.createRange(1, 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        ledger.createRange(1, 1e18);
        try ledger.createRange(1, 5e17) { revert("expected RangeExists"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RangeExists.selector)));
        }
        require(ledger.rangeLiquidity(1) == 1e18);
    }

    function testGrowReverts() external {
        MarlinRangeFeeLedger ledger = new MarlinRangeFeeLedger();
        try ledger.grow(1, 1e18) { revert("expected NoSuchRange"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoSuchRange.selector)));
        }
        ledger.createRange(1, 1e18);
        try ledger.grow(1, 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(ledger.tickCursor() == 0);
    }

    function testOpenPositionReverts() external {
        MarlinRangeFeeLedger ledger = new MarlinRangeFeeLedger();
        ledger.createRange(1, 1e18);
        try ledger.openPosition(7, 1, 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        try ledger.openPosition(7, 2, 1e17) { revert("expected NoSuchRange"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoSuchRange.selector)));
        }
        ledger.openPosition(7, 1, 1e17);
        try ledger.openPosition(7, 1, 1e17) { revert("expected PositionExists"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PositionExists.selector)));
        }
    }

    function testSettleAndCollectReverts() external {
        MarlinRangeFeeLedger ledger = new MarlinRangeFeeLedger();
        try ledger.requestSettle(9) { revert("expected NoSuchPosition"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoSuchPosition.selector)));
        }
        ledger.createRange(1, 1e18);
        ledger.openPosition(9, 1, 1e18);
        try ledger.executeSettle(9) { revert("expected NoPendingRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingRequest.selector)));
        }
        ledger.requestSettle(9);
        try ledger.requestSettle(9) { revert("expected SettlementPending"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SettlementPending.selector)));
        }
        ledger.executeSettle(9);
        try ledger.collect(9) { revert("expected ZeroOwed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroOwed.selector)));
        }
    }

    function testCollectNotOwnerReverts() external {
        MarlinRangeFeeLedger ledger = new MarlinRangeFeeLedger();
        address owner = address(0xC0FFEE);
        ledger.createRange(1, 1e18);
        vm.prank(owner);
        ledger.openPosition(9, 1, 1e18);
        ledger.grow(1, 1e18);
        ledger.requestSettle(9);
        ledger.executeSettle(9);
        try ledger.collect(9) { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }
    }
}
