// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {HemlockMerkleBatch} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MockToken is IERC20 {
    mapping(address => uint256) private balances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        uint256 fromBalance = balances[msg.sender];
        require(fromBalance >= amount, "insufficient");
        balances[msg.sender] = fromBalance - amount;
        balances[to] += amount;
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

contract HemlockMerkleBatchPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testDistinctFarApartIndicesRemainIndependentlyClaimable() external {
        address account = address(0xABCD);
        uint256[] memory indices = new uint256[](2);
        uint256[] memory amounts = new uint256[](2);
        indices[0] = 5;
        indices[1] = 65541;
        amounts[0] = 9;
        amounts[1] = 12;

        bytes32[] memory leaves = _leavesFor(account, indices, amounts);
        MockToken token = new MockToken();
        HemlockMerkleBatch drop = new HemlockMerkleBatch(token, _root(leaves));
        token.mint(address(drop), 21);

        uint256[] memory firstIdx = new uint256[](1);
        uint256[] memory firstAmt = new uint256[](1);
        bytes32[][] memory firstProofs = new bytes32[][](1);
        firstIdx[0] = indices[0];
        firstAmt[0] = amounts[0];
        firstProofs[0] = _proof(leaves, 0);

        uint256[] memory secondIdx = new uint256[](1);
        uint256[] memory secondAmt = new uint256[](1);
        bytes32[][] memory secondProofs = new bytes32[][](1);
        secondIdx[0] = indices[1];
        secondAmt[0] = amounts[1];
        secondProofs[0] = _proof(leaves, 1);

        address relayer = address(0x5555);
        vm.prank(relayer);
        drop.claimMany(account, firstIdx, firstAmt, firstProofs);
        vm.prank(relayer);
        drop.claimMany(account, secondIdx, secondAmt, secondProofs);

        require(token.balanceOf(account) == 21, "second valid claim blocked or unpaid");
        require(drop.isClaimed(indices[0]), "first index not marked");
        require(drop.isClaimed(indices[1]), "second index not marked");
    }

    function testBitmapWordsForFarApartIndicesMustDiffer() external {
        address account = address(0x9999);
        uint256[] memory indices = new uint256[](2);
        uint256[] memory amounts = new uint256[](2);
        indices[0] = 7;
        indices[1] = 65543;
        amounts[0] = 1;
        amounts[1] = 2;

        bytes32[] memory leaves = _leavesFor(account, indices, amounts);
        MockToken token = new MockToken();
        HemlockMerkleBatch drop = new HemlockMerkleBatch(token, _root(leaves));
        token.mint(address(drop), 3);

        uint256[] memory firstIdx = new uint256[](1);
        uint256[] memory firstAmt = new uint256[](1);
        bytes32[][] memory firstProofs = new bytes32[][](1);
        firstIdx[0] = indices[0];
        firstAmt[0] = amounts[0];
        firstProofs[0] = _proof(leaves, 0);
        drop.claimMany(account, firstIdx, firstAmt, firstProofs);

        uint256 lowWord = indices[0] >> 8;
        uint256 highWord = indices[1] >> 8;
        require(lowWord != highWord, "setup failed");
        require(drop.claimedWord(lowWord) != 0, "expected low word set");
        require(drop.claimedWord(highWord) == 0, "unclaimed distant word changed");
    }

    function _leavesFor(address account, uint256[] memory indices, uint256[] memory amounts) private pure returns (bytes32[] memory leaves) {
        leaves = new bytes32[](indices.length);
        for (uint256 i = 0; i < indices.length; ++i) {
            leaves[i] = keccak256(abi.encode(indices[i], account, amounts[i]));
        }
    }

    function _root(bytes32[] memory leaves) private pure returns (bytes32) {
        require(leaves.length > 0, "no leaves");
        bytes32[] memory level = leaves;
        while (level.length > 1) {
            uint256 nextLen = (level.length + 1) / 2;
            bytes32[] memory next = new bytes32[](nextLen);
            uint256 j;
            for (uint256 i = 0; i < level.length; i += 2) {
                bytes32 a = level[i];
                bytes32 b = i + 1 < level.length ? level[i + 1] : level[i];
                next[j] = _hashPair(a, b);
                ++j;
            }
            level = next;
        }
        return level[0];
    }

    function _proof(bytes32[] memory leaves, uint256 index) private pure returns (bytes32[] memory) {
        require(leaves.length > 0, "no leaves");
        uint256 n = leaves.length;
        uint256 depth;
        uint256 temp = n;
        while (temp > 1) {
            temp = (temp + 1) / 2;
            ++depth;
        }

        bytes32[] memory proofTemp = new bytes32[](depth);
        uint256 proofLen;
        bytes32[] memory level = leaves;
        uint256 idx = index;

        while (level.length > 1) {
            uint256 pairIndex = idx ^ 1;
            if (pairIndex >= level.length) {
                pairIndex = idx;
            }
            proofTemp[proofLen] = level[pairIndex];
            ++proofLen;

            uint256 nextLen = (level.length + 1) / 2;
            bytes32[] memory next = new bytes32[](nextLen);
            uint256 j;
            for (uint256 i = 0; i < level.length; i += 2) {
                bytes32 a = level[i];
                bytes32 b = i + 1 < level.length ? level[i + 1] : level[i];
                next[j] = _hashPair(a, b);
                ++j;
            }
            level = next;
            idx /= 2;
        }

        bytes32[] memory out = new bytes32[](proofLen);
        for (uint256 i = 0; i < proofLen; ++i) {
            out[i] = proofTemp[i];
        }
        return out;
    }

    function _hashPair(bytes32 a, bytes32 b) private pure returns (bytes32) {
        return a <= b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }
}
