// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TidelineRateMintBridge} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract TidelineRateMintBridgePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant RELAYER = address(0xA11CE);
    address private constant GUARDIAN = address(0x60A12D);

    function testGuardianCannotMint() external {
        TidelineRateMintBridge bridge = new TidelineRateMintBridge(RELAYER, GUARDIAN, 3600, 1000 ether, 400 ether);
        vm.prank(GUARDIAN);
        try bridge.mint(GUARDIAN, 100 ether) { revert("expected NotRelayer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRelayer.selector)));
        }
    }

    function testGuardianMintAttemptLeavesLedgerUntouched() external {
        TidelineRateMintBridge bridge = new TidelineRateMintBridge(RELAYER, GUARDIAN, 3600, 1000 ether, 400 ether);
        vm.prank(GUARDIAN);
        try bridge.mint(address(0xB0B), 100 ether) {} catch {}
        require(bridge.totalSupply() == 0, "supply changed by pause-only role");
        require(bridge.epochTotal() == 0, "epoch total changed by pause-only role");
        require(bridge.balanceOf(address(0xB0B)) == 0, "balance changed by pause-only role");
    }

    function testEpochTotalNeverExceedsCapAcrossMints() external {
        TidelineRateMintBridge bridge = new TidelineRateMintBridge(RELAYER, GUARDIAN, 3600, 1000 ether, 400 ether);
        vm.prank(RELAYER);
        bridge.mint(address(0xB0B), 400 ether);
        vm.prank(RELAYER);
        bridge.mint(address(0xC0C), 400 ether);
        require(bridge.epochTotal() == 800 ether);
        require(bridge.epochTotal() <= bridge.epochCap(), "epoch total above cap");
        require(bridge.totalSupply() == 800 ether);
    }
}
