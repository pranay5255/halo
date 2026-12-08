// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OrchardFeeSchedule} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract OrchardFeeScheduleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event SettingApplied(uint8 indexed key, uint64 value);

    function testScheduleRecordsDueTime() external {
        OrchardFeeSchedule ledger = new OrchardFeeSchedule();
        ledger.schedule(0, 20);
        (uint64 next, uint256 due) = ledger.pending(0);
        require(next == 20 && due == block.timestamp + 172800 && ledger.current(0) == 0);
    }

    function testAdministratorAppliesChangeAndEmits() external {
        OrchardFeeSchedule ledger = new OrchardFeeSchedule();
        ledger.schedule(0, 40);
        vm.warp(block.timestamp + 172801);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit SettingApplied(0, 40);
        ledger.applyChange(0);
        require(ledger.current(0) == 40);
    }

    function testSettingAboveLimitIsRejected() external {
        OrchardFeeSchedule ledger = new OrchardFeeSchedule();
        try ledger.schedule(0, 101) { revert("expected InvalidSetting"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSetting.selector)));
        }
    }

    function testUntimelyApplicationDoesNotClearPending() external {
        OrchardFeeSchedule ledger = new OrchardFeeSchedule();
        ledger.schedule(0, 16);
        try ledger.applyChange(0) { revert("expected NotDue"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotDue.selector)));
        }
        (uint64 next,) = ledger.pending(0);
        require(next == 16);
    }
}
