// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {HearthVoteEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function startPrank(address sender) external;
    function stopPrank() external;
    function warp(uint256 timestamp) external;
}

contract HearthVoteEscrowPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testWeightNeverExceedsLockedAmount() external {
        // term is not a whole multiple of one day
        HearthVoteEscrow escrow = new HearthVoteEscrow(uint64(84 hours), 10 ether);
        address depositor = address(0xDE00);
        vm.deal(depositor, 2 ether);
        vm.startPrank(depositor);
        escrow.lock{value: 1 ether}();
        require(
            escrow.weightOf(depositor) <= escrow.lockedOf(depositor),
            "reported weight must never exceed the locked amount"
        );
        vm.stopPrank();
    }

    function testWeightFollowsLinearDecayBetweenBoundaries() external {
        HearthVoteEscrow escrow = new HearthVoteEscrow(uint64(4 days), 10 ether);
        address depositor = address(0xDE01);
        vm.deal(depositor, 2 ether);
        vm.startPrank(depositor);
        escrow.lock{value: 1 ether}();
        vm.warp(block.timestamp + 1 days + 1);
        uint256 expected = (uint256(1 ether) * (uint256(3 days) - 1)) / uint256(4 days);
        require(
            escrow.weightOf(depositor) == expected,
            "weight must decay continuously, not in whole-day steps"
        );
        vm.stopPrank();
    }

    function testCheckpointedWeightFollowsLinearDecay() external {
        HearthVoteEscrow escrow = new HearthVoteEscrow(uint64(4 days), 10 ether);
        address depositor = address(0xDE02);
        vm.deal(depositor, 2 ether);
        vm.startPrank(depositor);
        escrow.lock{value: 1 ether}();
        vm.warp(block.timestamp + 1 days + 1);
        escrow.checkpoint();
        uint256 expected = (uint256(1 ether) * (uint256(3 days) - 1)) / uint256(4 days);
        require(
            escrow.getPastWeight(depositor, block.number) == expected,
            "checkpoint must store the continuously decayed weight"
        );
        vm.stopPrank();
    }
}
