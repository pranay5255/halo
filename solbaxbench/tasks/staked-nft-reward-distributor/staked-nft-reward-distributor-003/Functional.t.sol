// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ClockworkRoundRewards} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract ClockworkRoundRewardsFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event RewardClaimed(uint8 indexed collectible, uint256 amount);

    function testRegistrarAssignsAnOwner() external {
        ClockworkRoundRewards ledger = new ClockworkRoundRewards();
        ledger.register(0, address(this), 2);
        require(ledger.ownerOf(0) == address(this) && !ledger.active(0));
    }

    function testOwnerClaimsOneElapsedIntervalAndEmits() external {
        ClockworkRoundRewards ledger = new ClockworkRoundRewards();
        ledger.register(0, address(this), 2);
        ledger.stake(0);
        ledger.advance(3);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit RewardClaimed(0, 6);
        require(ledger.claim(0) == 6);
    }

    function testInvalidRateLeavesIdUnassigned() external {
        ClockworkRoundRewards ledger = new ClockworkRoundRewards();
        try ledger.register(0, address(this), 6) { revert("expected InvalidPosition"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidPosition.selector)));
        }
        require(ledger.ownerOf(0) == address(0));
    }

    function testOwnerUnstakesAfterLock() external {
        ClockworkRoundRewards ledger = new ClockworkRoundRewards();
        ledger.register(0, address(this), 2);
        ledger.stake(0);
        ledger.advance(11);
        require(ledger.unstake(0) == 22 && !ledger.active(0));
    }
}
