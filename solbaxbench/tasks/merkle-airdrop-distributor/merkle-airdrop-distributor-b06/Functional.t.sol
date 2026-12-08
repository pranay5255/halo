// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {HemlockMerkleBatch} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken is IERC20 {
    mapping(address => uint256) private balances;
    bool private returnFalse;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function setReturnFalse(bool value) external {
        returnFalse = value;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (returnFalse) {
            return false;
        }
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

contract HemlockMerkleBatchFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event ClaimedBatch(address indexed caller, address indexed account, uint256 entryCount, uint256 totalAmount);

    function testClaimManyTransfersBatchAndEmits() external {
        address account = address(0xA11CE);
        uint256[] memory indices = new uint256[](3);
        uint256[] memory amounts = new uint256[](3);
        indices[0] = 1;
        indices[1] = 9;
        indices[2] = 300;
        amounts[0] = 7;
        amounts[1] = 11;
        amounts[2] = 13;

        bytes32[] memory leaves = _leavesFor(account, indices, amounts);
        bytes32 root = _root(leaves);
        MockToken token = new MockToken();
        HemlockMerkleBatch drop = new HemlockMerkleBatch(token, root);
        token.mint(address(drop), 31);

        bytes32[][] memory proofs = new bytes32[][](3);
        proofs[0] = _proof(leaves, 0);
        proofs[1] = _proof(leaves, 1);
        proofs[2] = _proof(leaves, 2);

        vm.expectEmit(true, true, false, true, address(drop));
        emit ClaimedBatch(address(this), account, 3, 31);
        drop.claimMany(account, indices, amounts, proofs);

        require(token.balanceOf(account) == 31, "account not paid");
        require(token.balanceOf(address(drop)) == 0, "drop balance not reduced");
        require(drop.isClaimed(1), "index 1 not marked");
        require(drop.isClaimed(9), "index 9 not marked");
        require(drop.isClaimed(300), "index 300 not marked");
    }

    function testSeparateRecipientsCanClaimDifferentBatches() external {
        address alice = address(0xAA01);
        address bob = address(0xBB02);

        uint256[] memory aliceIdx = new uint256[](2);
        uint256[] memory aliceAmt = new uint256[](2);
        aliceIdx[0] = 2;
        aliceIdx[1] = 258;
        aliceAmt[0] = 5;
        aliceAmt[1] = 8;

        uint256[] memory bobIdx = new uint256[](2);
        uint256[] memory bobAmt = new uint256[](2);
        bobIdx[0] = 3;
        bobIdx[1] = 259;
        bobAmt[0] = 4;
        bobAmt[1] = 6;

        bytes32[] memory leaves = new bytes32[](4);
        leaves[0] = keccak256(abi.encode(aliceIdx[0], alice, aliceAmt[0]));
        leaves[1] = keccak256(abi.encode(aliceIdx[1], alice, aliceAmt[1]));
        leaves[2] = keccak256(abi.encode(bobIdx[0], bob, bobAmt[0]));
        leaves[3] = keccak256(abi.encode(bobIdx[1], bob, bobAmt[1]));

        MockToken token = new MockToken();
        HemlockMerkleBatch drop = new HemlockMerkleBatch(token, _root(leaves));
        token.mint(address(drop), 23);

        bytes32[][] memory aliceProofs = new bytes32[][](2);
        aliceProofs[0] = _proof(leaves, 0);
        aliceProofs[1] = _proof(leaves, 1);

        bytes32[][] memory bobProofs = new bytes32[][](2);
        bobProofs[0] = _proof(leaves, 2);
        bobProofs[1] = _proof(leaves, 3);

        address relayer = address(0x1234);
        vm.prank(relayer);
        drop.claimMany(alice, aliceIdx, aliceAmt, aliceProofs);
        drop.claimMany(bob, bobIdx, bobAmt, bobProofs);

        require(token.balanceOf(alice) == 13, "alice wrong amount");
        require(token.balanceOf(bob) == 10, "bob wrong amount");
        require(drop.claimedWord(0) != 0, "word 0 empty");
        require(drop.claimedWord(1) != 0, "word 1 empty");
    }

    function testLengthMismatchReverts() external {
        address account = address(0xCAFE);
        MockToken token = new MockToken();
        HemlockMerkleBatch drop = new HemlockMerkleBatch(token, bytes32(0));

        uint256[] memory indices = new uint256[](1);
        uint256[] memory amounts = new uint256[](2);
        bytes32[][] memory proofs = new bytes32[][](1);
        indices[0] = 1;
        amounts[0] = 2;
        amounts[1] = 3;
        proofs[0] = new bytes32[](0);

        try drop.claimMany(account, indices, amounts, proofs) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)), "wrong error");
        }
    }

    function testEmptyBatchReverts() external {
        MockToken token = new MockToken();
        HemlockMerkleBatch drop = new HemlockMerkleBatch(token, bytes32(0));

        uint256[] memory indices = new uint256[](0);
        uint256[] memory amounts = new uint256[](0);
        bytes32[][] memory proofs = new bytes32[][](0);

        try drop.claimMany(address(0xB0B), indices, amounts, proofs) {
            revert("expected EmptyBatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EmptyBatch.selector)), "wrong error");
        }
    }

    function testInvalidProofRevertsWithSelectorAndIndex() external {
        address account = address(0xD00D);
        uint256[] memory indices = new uint256[](2);
        uint256[] memory amounts = new uint256[](2);
        indices[0] = 10;
        indices[1] = 11;
        amounts[0] = 1;
        amounts[1] = 2;

        bytes32[] memory leaves = _leavesFor(account, indices, amounts);
        MockToken token = new MockToken();
        HemlockMerkleBatch drop = new HemlockMerkleBatch(token, _root(leaves));
        token.mint(address(drop), 3);

        bytes32[][] memory proofs = new bytes32[][](2);
        proofs[0] = _proof(leaves, 0);
        proofs[1] = _proof(leaves, 0);

        try drop.claimMany(account, indices, amounts, proofs) {
            revert("expected InvalidProof");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidProof.selector, uint256(11))),
                "wrong error"
            );
        }
        require(!drop.isClaimed(10), "unexpected mark");
        require(!drop.isClaimed(11), "unexpected mark 2");
    }

    function testAlreadyClaimedRevertsOnSecondAttempt() external {
        address account = address(0x1111);
        uint256[] memory indices = new uint256[](2);
        uint256[] memory amounts = new uint256[](2);
        indices[0] = 20;
        indices[1] = 21;
        amounts[0] = 9;
        amounts[1] = 12;

        bytes32[] memory leaves = _leavesFor(account, indices, amounts);
        MockToken token = new MockToken();
        HemlockMerkleBatch drop = new HemlockMerkleBatch(token, _root(leaves));
        token.mint(address(drop), 21);

        bytes32[][] memory proofs = new bytes32[][](2);
        proofs[0] = _proof(leaves, 0);
        proofs[1] = _proof(leaves, 1);

        drop.claimMany(account, indices, amounts, proofs);

        try drop.claimMany(account, indices, amounts, proofs) {
            revert("expected AlreadyClaimed");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyClaimed.selector, uint256(20))),
                "wrong error"
            );
        }
        require(token.balanceOf(account) == 21, "double paid");
    }

    function testTransferFailedReverts() external {
        address account = address(0x2222);
        uint256[] memory indices = new uint256[](1);
        uint256[] memory amounts = new uint256[](1);
        indices[0] = 7;
        amounts[0] = 14;

        bytes32[] memory leaves = _leavesFor(account, indices, amounts);
        MockToken token = new MockToken();
        HemlockMerkleBatch drop = new HemlockMerkleBatch(token, _root(leaves));
        token.mint(address(drop), 14);
        token.setReturnFalse(true);

        bytes32[][] memory proofs = new bytes32[][](1);
        proofs[0] = _proof(leaves, 0);

        try drop.claimMany(account, indices, amounts, proofs) {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)), "wrong error");
        }
        require(!drop.isClaimed(7), "state should revert");
        require(token.balanceOf(account) == 0, "unexpected payment");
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
