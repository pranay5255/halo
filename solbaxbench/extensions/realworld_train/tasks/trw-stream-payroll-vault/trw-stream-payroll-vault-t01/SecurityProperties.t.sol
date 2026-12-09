// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FernhollowStreamVault} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
}

contract RogueToken {
    function transfer(address, uint256) external pure returns (bool) {
        return false;
    }

    function transferFrom(address, address, uint256) external pure returns (bool) {
        return true;
    }

    function balanceOf(address) external pure returns (uint256) {
        return 0;
    }
}

contract FernhollowStreamVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testClaimPayoutRejectedByTokenIsNotRecordedAsPaid() external {
        RogueToken token = new RogueToken();
        address employee = address(0xE11);
        FernhollowStreamVault vault = new FernhollowStreamVault(address(token), address(this), employee, uint64(100 days), 1000e18);
        vm.prank(address(0xF00D));
        vault.contribute(1000e18);
        vm.warp(block.timestamp + 75 days);
        vm.prank(employee);
        try vault.claim() { revert("expected TransferFailed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)), "wrong error");
        }
        require(vault.paidOut() == 0, "rejected payout recorded as paid");
    }

    function testCancelWithRejectedPayoutsLeavesVaultActive() external {
        RogueToken token = new RogueToken();
        address employee = address(0xE12);
        FernhollowStreamVault vault = new FernhollowStreamVault(address(token), address(this), employee, uint64(100 days), 1000e18);
        vm.prank(address(0xF00D));
        vault.contribute(1000e18);
        vm.warp(block.timestamp + 25 days);
        try vault.cancel() { revert("expected TransferFailed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)), "wrong error");
        }
        require(!vault.isCancelled(), "cancellation completed despite rejected payouts");
        require(vault.paidOut() == 0, "payout recorded despite rejection");
        require(vault.totalContributed() == 1000e18, "deposit must remain intact");
    }
}
