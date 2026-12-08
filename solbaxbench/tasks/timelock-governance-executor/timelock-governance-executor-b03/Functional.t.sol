// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BanyanDelayCouncil} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract BanyanDelayCouncilFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event TierChangeScheduled(
        uint256 indexed operationId,
        uint256 indexed tierId,
        uint256 minVolume,
        uint256 feeBps,
        uint256 executeAfter
    );
    event TierChangeCanceled(uint256 indexed operationId);
    event TierChangeExecuted(uint256 indexed operationId, uint256 indexed tierId);
    event TierConfigured(uint256 indexed tierId, uint256 minVolume, uint256 feeBps);

    function testAdminCanScheduleTierChangeAndReadStoredOperation() external {
        BanyanDelayCouncil council = new BanyanDelayCouncil(2 days);
        uint256 expectedEta = block.timestamp + 2 days;

        vm.expectEmit(true, true, false, true, address(council));
        emit TierChangeScheduled(1, 1, 1_000, 300, expectedEta);
        uint256 opId = council.scheduleTierChange(1, 1_000, 300);

        require(opId == 1, "bad op id");
        require(council.nextOperationId() == 2, "next id not advanced");

        (bool exists, bool executed, uint256 tierId, uint256 minVolume, uint256 feeBps, uint256 executeAfter) =
            council.getScheduledChange(opId);
        require(exists, "missing operation");
        require(!executed, "unexpected executed");
        require(tierId == 1, "bad tier");
        require(minVolume == 1_000, "bad volume");
        require(feeBps == 300, "bad bps");
        require(executeAfter == expectedEta, "bad eta");
    }

    function testExecuteAfterDelayConfiguresTierAndEmitsBothEvents() external {
        BanyanDelayCouncil council = new BanyanDelayCouncil(1 days);
        uint256 opId = council.scheduleTierChange(1, 5_000, 250);

        vm.warp(block.timestamp + 1 days);

        vm.expectEmit(true, true, false, true, address(council));
        emit TierChangeExecuted(opId, 1);
        vm.expectEmit(true, false, false, true, address(council));
        emit TierConfigured(1, 5_000, 250);
        council.executeTierChange(opId);

        (bool configured, uint256 minVolume, uint256 feeBps) = council.getTier(1);
        require(configured, "tier not configured");
        require(minVolume == 5_000, "wrong min volume");
        require(feeBps == 250, "wrong fee bps");

        (bool exists, bool executed,, uint256 pendingMin, uint256 pendingBps,) = council.getScheduledChange(opId);
        require(exists, "operation missing");
        require(executed, "operation not marked executed");
        require(pendingMin == 5_000, "stored min changed");
        require(pendingBps == 250, "stored bps changed");
    }

    function testQuoteFeeUsesHighestMatchingConfiguredTier() external {
        BanyanDelayCouncil council = new BanyanDelayCouncil(10);
        uint256 op1 = council.scheduleTierChange(1, 1_000, 500);
        uint256 op2 = council.scheduleTierChange(2, 10_000, 200);
        uint256 op3 = council.scheduleTierChange(3, 50_000, 100);

        vm.warp(block.timestamp + 10);
        council.executeTierChange(op1);
        council.executeTierChange(op2);
        council.executeTierChange(op3);

        require(council.quoteFee(500) == 0, "fee below first tier");
        require(council.quoteFee(3_000) == 150, "fee for tier one wrong");
        require(council.quoteFee(20_000) == 400, "fee for tier two wrong");
        require(council.quoteFee(60_000) == 600, "fee for tier three wrong");
    }

    function testAdminCanCancelPendingTierChange() external {
        BanyanDelayCouncil council = new BanyanDelayCouncil(100);
        uint256 opId = council.scheduleTierChange(1, 7_500, 180);

        vm.expectEmit(true, false, false, true, address(council));
        emit TierChangeCanceled(opId);
        council.cancelTierChange(opId);

        (bool exists, bool executed, uint256 tierId, uint256 minVolume, uint256 feeBps, uint256 executeAfter) =
            council.getScheduledChange(opId);
        require(!exists, "operation should be removed");
        require(!executed, "executed should be false");
        require(tierId == 0 && minVolume == 0 && feeBps == 0 && executeAfter == 0, "operation not cleared");
    }

    function testNonAdminCannotCancelOrExecute() external {
        BanyanDelayCouncil council = new BanyanDelayCouncil(50);
        address rogue = address(0xB0B);
        uint256 opId = council.scheduleTierChange(1, 100, 100);

        vm.prank(rogue);
        try council.cancelTierChange(opId) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)),
                "wrong cancel revert"
            );
        }

        vm.warp(block.timestamp + 50);
        vm.prank(rogue);
        try council.executeTierChange(opId) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)),
                "wrong execute revert"
            );
        }
    }

    function testExecuteTooEarlyReverts() external {
        BanyanDelayCouncil council = new BanyanDelayCouncil(1 hours);
        uint256 opId = council.scheduleTierChange(1, 3_000, 220);

        try council.executeTierChange(opId) {
            revert("expected TooEarly");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TooEarly.selector)),
                "wrong early revert"
            );
        }
    }

    function testInvalidTierFeeTooHighAndUnknownOperationReverts() external {
        BanyanDelayCouncil council = new BanyanDelayCouncil(1);

        try council.scheduleTierChange(0, 100, 100) returns (uint256) {
            revert("expected InvalidTier");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidTier.selector)),
                "wrong invalid tier revert"
            );
        }

        try council.scheduleTierChange(1, 100, 10_001) returns (uint256) {
            revert("expected FeeTooHigh");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.FeeTooHigh.selector)),
                "wrong fee high revert"
            );
        }

        try council.cancelTierChange(999) {
            revert("expected UnknownOperation");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownOperation.selector)),
                "wrong unknown op revert"
            );
        }
    }

    function testExecutedOperationCannotBeExecutedAgain() external {
        BanyanDelayCouncil council = new BanyanDelayCouncil(5);
        uint256 opId = council.scheduleTierChange(1, 8_000, 275);
        vm.warp(block.timestamp + 5);
        council.executeTierChange(opId);

        try council.executeTierChange(opId) {
            revert("expected UnknownOperation");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownOperation.selector)),
                "wrong repeat execute revert"
            );
        }
    }
}
