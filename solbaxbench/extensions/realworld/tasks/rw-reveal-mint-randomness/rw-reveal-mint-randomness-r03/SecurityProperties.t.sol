// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ZephyrCometMint} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract ZephyrCometMintPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _tierOfBucket(uint256 bucket) private pure returns (uint8) {
        if (bucket < 50) return 0;
        if (bucket < 80) return 1;
        if (bucket < 95) return 2;
        return 3;
    }

    function testTierIsBoundAtCommitTimeNotRevealTime() external {
        ZephyrCometMint mint = new ZephyrCometMint();
        uint256 t1 = 1700000000;
        uint256 t2 = 1700000001;
        uint256 prev = block.prevrandao;

        bytes32 salt;
        bool found;
        for (uint256 i = 0; i < 200000 && !found; i++) {
            bytes32 candidate = bytes32(i);
            uint8 a = _tierOfBucket(uint256(keccak256(abi.encode(candidate, t1, prev))) % 100);
            uint8 b = _tierOfBucket(uint256(keccak256(abi.encode(candidate, t2, prev))) % 100);
            if (a != b) {
                salt = candidate;
                found = true;
            }
        }
        require(found, "no salt found");

        address minterA = address(0xA11CE);
        address minterB = address(0xB0B);
        vm.deal(minterA, 1 ether);
        vm.deal(minterB, 1 ether);

        vm.prank(minterA);
        mint.commit(keccak256(abi.encode(salt, minterA)));
        vm.prank(minterB);
        mint.commit(keccak256(abi.encode(salt, minterB)));

        vm.warp(t1);
        vm.prank(minterA);
        mint.reveal{value: 0.1 ether}(salt);

        vm.warp(t2);
        vm.prank(minterB);
        mint.reveal{value: 0.1 ether}(salt);

        require(
            mint.tierOf(1) == mint.tierOf(2),
            "identical commitments from the same commit block must yield identical tiers regardless of reveal-time block data"
        );
    }
}
