// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LanternVenueCapacity} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract LanternVenueCapacityFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event SettingApplied(uint8 indexed key, uint64 value);

    function testScheduleRecordsDueTime() external {
        LanternVenueCapacity ledger = new LanternVenueCapacity();
        ledger.schedule(0, 20);
        (uint64 next, uint256 due) = ledger.pending(0);
        require(next == 20 && due == block.timestamp + 86400 && ledger.current(0) == 0);
    }

    function testAdministratorAppliesChangeAndEmits() external {
        LanternVenueCapacity ledger = new LanternVenueCapacity();
        ledger.schedule(0, 40);
        vm.warp(block.timestamp + 86401);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit SettingApplied(0, 40);
        ledger.applyChange(0);
        require(ledger.current(0) == 40);
    }

    function testSettingAboveLimitIsRejected() external {
        LanternVenueCapacity ledger = new LanternVenueCapacity();
        try ledger.schedule(0, 10001) { revert("expected InvalidSetting"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSetting.selector)));
        }
    }

    function testUntimelyApplicationDoesNotClearPending() external {
        LanternVenueCapacity ledger = new LanternVenueCapacity();
        ledger.schedule(0, 16);
        try ledger.applyChange(0) { revert("expected NotDue"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotDue.selector)));
        }
        (uint64 next,) = ledger.pending(0);
        require(next == 16);
    }
}
