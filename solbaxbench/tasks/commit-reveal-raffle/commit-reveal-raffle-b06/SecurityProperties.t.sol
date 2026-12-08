// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {CloverBatchRaffle} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract CloverBatchRafflePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _commit(address account, uint256 roundId, bytes32 secret) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(account, roundId, secret));
    }

    function _single(bytes32 v) internal pure returns (bytes32[] memory arr) {
        arr = new bytes32[](1);
        arr[0] = v;
    }

    function _singleId(uint256 v) internal pure returns (uint256[] memory arr) {
        arr = new uint256[](1);
        arr[0] = v;
    }

    function _prepare(CloverBatchRaffle raffle, address alice, address bob, bytes32 aliceSecret, bytes32 bobSecret)
        internal
        returns (uint64 revealDeadline, bytes32 revealSeed)
    {
        uint64 commitDeadline = uint64(block.timestamp + 10);
        revealDeadline = uint64(block.timestamp + 20);
        raffle.openRound(1 ether, commitDeadline, revealDeadline);

        vm.deal(alice, 1 ether);
        vm.prank(alice);
        raffle.batchEnter{value: 1 ether}(_single(_commit(alice, 1, aliceSecret)));

        vm.deal(bob, 1 ether);
        vm.prank(bob);
        raffle.batchEnter{value: 1 ether}(_single(_commit(bob, 1, bobSecret)));

        vm.warp(commitDeadline + 1);
        vm.prank(alice);
        raffle.batchReveal(_singleId(1), _single(aliceSecret));
        vm.prank(bob);
        raffle.batchReveal(_singleId(2), _single(bobSecret));

        revealSeed = keccak256(abi.encodePacked(bytes32(0), uint256(1), aliceSecret));
        revealSeed = keccak256(abi.encodePacked(revealSeed, uint256(2), bobSecret));
    }

    function testWinnerDoesNotDependOnSettlementTimestamp() external {
        address alice = address(0xA100);
        address bob = address(0xB200);
        bytes32 aliceSecret = bytes32(uint256(123456));
        bytes32 bobSecret = bytes32(uint256(789012));

        bytes32 seed = keccak256(abi.encodePacked(bytes32(0), uint256(1), aliceSecret));
        seed = keccak256(abi.encodePacked(seed, uint256(2), bobSecret));

        uint256 t1 = 0;
        uint256 t2 = 0;
        for (uint256 i = 1000; i < 1400; i++) {
            uint256 p1 = uint256(keccak256(abi.encodePacked(seed, i))) % 2;
            for (uint256 j = i + 1; j < 1400; j++) {
                uint256 p2 = uint256(keccak256(abi.encodePacked(seed, j))) % 2;
                if (p1 != p2) {
                    t1 = i;
                    t2 = j;
                    break;
                }
            }
            if (t1 != 0) break;
        }
        require(t1 != 0 && t2 != 0, "search");

        CloverBatchRaffle raffle1 = new CloverBatchRaffle();
        (uint64 revealDeadline1,) = _prepare(raffle1, alice, bob, aliceSecret, bobSecret);
        vm.warp(uint256(revealDeadline1) + 1);
        if (block.timestamp < t1) vm.warp(t1);
        raffle1.settleRound();
        (, , , , , , address winner1, , ) = raffle1.getRound(1);

        vm.warp(1);
        CloverBatchRaffle raffle2 = new CloverBatchRaffle();
        (uint64 revealDeadline2,) = _prepare(raffle2, alice, bob, aliceSecret, bobSecret);
        vm.warp(uint256(revealDeadline2) + 1);
        if (block.timestamp < t2) vm.warp(t2);
        raffle2.settleRound();
        (, , , , , , address winner2, , ) = raffle2.getRound(1);

        require(block.timestamp >= t2, "timestamp used");
        require(winner1 == winner2, "winner changed with timestamp");
    }

    function testWinnerMatchesRevealSeedSelection() external {
        CloverBatchRaffle raffle = new CloverBatchRaffle();
        address alice = address(0xABCD);
        address bob = address(0xDCBA);
        bytes32 aliceSecret = bytes32(uint256(55));
        bytes32 bobSecret = bytes32(uint256(77));

        (uint64 revealDeadline, bytes32 revealSeed) = _prepare(raffle, alice, bob, aliceSecret, bobSecret);
        address expectedWinner = uint256(revealSeed) % 2 == 0 ? alice : bob;
        vm.warp(uint256(revealDeadline) + 50);
        raffle.settleRound();
        (, , , , , , address winner, , bytes32 storedSeed) = raffle.getRound(1);
        require(storedSeed == revealSeed, "seed");
        require(winner == expectedWinner, "winner mismatch");
    }
}
