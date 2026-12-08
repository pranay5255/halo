// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {AspenMerkleFeeDrop} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken is IERC20 {
    mapping(address => uint256) private balances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function transfer(address to, uint256 amount) external override returns (bool) {
        if (balances[msg.sender] < amount) {
            return false;
        }
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }
}

contract AspenMerkleFeeDropFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Claimed(address indexed account, uint256 grossAmount, uint256 feeAmount, uint256 netAmount, uint8 tier);
    event FeeCollectorUpdated(address indexed newCollector);
    event FeeTiersUpdated(uint256 thresholdOne, uint256 feeBpsOne, uint256 thresholdTwo, uint256 feeBpsTwo, uint256 feeBpsThree);

    function testClaimTierOneTransfersNetAndFeeAndEmits() external {
        MockToken token = new MockToken();
        address user = address(0xA11CE);
        address collector = address(0xFEE1);
        uint256 amount = 100;
        bytes32 leaf = _leaf(user, amount);

        AspenMerkleFeeDrop drop = new AspenMerkleFeeDrop(token, leaf, collector, 100, 500, 500, 1000, 1500);
        token.mint(address(drop), 1000);

        vm.prank(user);
        vm.expectEmit(true, false, false, true, address(drop));
        emit Claimed(user, 100, 5, 95, 1);
        drop.claim(amount, new bytes32[](0));

        require(token.balanceOf(user) == 95, "user net");
        require(token.balanceOf(collector) == 5, "collector fee");
        require(drop.totalClaimed() == 100, "total claimed");
        require(drop.hasClaimed(user), "claimed flag");
    }

    function testClaimTierTwoAndTierThreeForMultipleActors() external {
        MockToken token = new MockToken();
        address alice = address(0xA1);
        address bob = address(0xB2);
        address collector = address(0xC3);
        uint256 aliceAmount = 300;
        uint256 bobAmount = 900;

        bytes32 aliceLeaf = _leaf(alice, aliceAmount);
        bytes32 bobLeaf = _leaf(bob, bobAmount);
        bytes32 root = _hashPair(aliceLeaf, bobLeaf);

        AspenMerkleFeeDrop drop = new AspenMerkleFeeDrop(token, root, collector, 100, 500, 500, 1000, 1500);
        token.mint(address(drop), 5000);

        bytes32[] memory aliceProof = new bytes32[](1);
        aliceProof[0] = bobLeaf;
        vm.prank(alice);
        drop.claim(aliceAmount, aliceProof);

        bytes32[] memory bobProof = new bytes32[](1);
        bobProof[0] = aliceLeaf;
        vm.prank(bob);
        drop.claim(bobAmount, bobProof);

        require(token.balanceOf(alice) == 270, "alice net");
        require(token.balanceOf(bob) == 765, "bob net");
        require(token.balanceOf(collector) == 165, "fees");
        require(drop.totalClaimed() == 1200, "gross total");
    }

    function testAdminCanUpdateFeeCollectorAndEmit() external {
        MockToken token = new MockToken();
        AspenMerkleFeeDrop drop = new AspenMerkleFeeDrop(token, bytes32(uint256(1)), address(0x1111), 100, 100, 500, 200, 300);
        address nextCollector = address(0x2222);

        vm.expectEmit(true, false, false, true, address(drop));
        emit FeeCollectorUpdated(nextCollector);
        drop.setFeeCollector(nextCollector);

        require(drop.feeCollector() == nextCollector, "collector updated");
    }

    function testAdminCanUpdateFeeTiersAndQuotesReflectSchedule() external {
        MockToken token = new MockToken();
        AspenMerkleFeeDrop drop = new AspenMerkleFeeDrop(token, bytes32(uint256(1)), address(0x1111), 100, 500, 500, 1000, 1500);

        vm.expectEmit(false, false, false, true, address(drop));
        emit FeeTiersUpdated(200, 250, 1000, 800, 1200);
        drop.setFeeTiers(200, 250, 1000, 800, 1200);

        (uint256 fee1, uint8 tier1) = drop.feeFor(200);
        (uint256 fee2, uint8 tier2) = drop.feeFor(700);
        (uint256 fee3, uint8 tier3) = drop.feeFor(1500);
        require(fee1 == 5 && tier1 == 1, "tier1");
        require(fee2 == 56 && tier2 == 2, "tier2");
        require(fee3 == 180 && tier3 == 3, "tier3");
        require(drop.quoteNetClaim(1500) == 1320, "quote net");
    }

    function testInvalidProofRevertsWithSelector() external {
        MockToken token = new MockToken();
        address user = address(0xA11CE);
        AspenMerkleFeeDrop drop = new AspenMerkleFeeDrop(token, bytes32(uint256(123)), address(0xFEE1), 100, 500, 500, 1000, 1500);
        token.mint(address(drop), 1000);

        vm.prank(user);
        try drop.claim(100, new bytes32[](0)) {
            revert("expected InvalidProof");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidProof.selector)), "wrong error");
        }
    }

    function testAlreadyClaimedRevertsWithSelector() external {
        MockToken token = new MockToken();
        address user = address(0xBEEF);
        bytes32 leaf = _leaf(user, 100);
        AspenMerkleFeeDrop drop = new AspenMerkleFeeDrop(token, leaf, address(0xFEE1), 100, 500, 500, 1000, 1500);
        token.mint(address(drop), 1000);

        vm.startPrank(user);
        drop.claim(100, new bytes32[](0));
        try drop.claim(100, new bytes32[](0)) {
            revert("expected AlreadyClaimed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyClaimed.selector)), "wrong error");
        }
        vm.stopPrank();
    }

    function testUnauthorizedAndBadConfigRevertsWithSelectors() external {
        MockToken token = new MockToken();
        AspenMerkleFeeDrop drop = new AspenMerkleFeeDrop(token, bytes32(uint256(1)), address(0x1111), 100, 500, 500, 1000, 1500);
        address rogue = address(0x9999);

        vm.prank(rogue);
        try drop.setFeeCollector(address(0x1234)) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)), "wrong collector auth error");
        }

        try drop.setFeeTiers(600, 1, 500, 2, 3) {
            revert("expected BadTierConfig");
        } catch (bytes memory reason2) {
            require(keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.BadTierConfig.selector)), "wrong bad config error");
        }
    }

    function _leaf(address account, uint256 amount) private pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(account, amount))));
    }

    function _hashPair(bytes32 a, bytes32 b) private pure returns (bytes32) {
        return a <= b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }
}
