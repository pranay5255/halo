// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TidelineRateMintBridge} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract TidelineRateMintBridgeFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant RELAYER = address(0xA11CE);
    address private constant GUARDIAN = address(0x60A12D);

    event Minted(address indexed to, uint256 amount, uint64 indexed epoch);
    event Burned(address indexed from, uint256 amount);
    event Paused(address indexed caller);
    event Unpaused(address indexed caller);
    event RelayerUpdated(address indexed relayer);

    function _deploy() private returns (TidelineRateMintBridge) {
        return new TidelineRateMintBridge(RELAYER, GUARDIAN, 3600, 1000 ether, 400 ether);
    }

    function testConstructorSetsRolesAndCaps() external {
        TidelineRateMintBridge bridge = _deploy();
        require(bridge.relayer() == RELAYER);
        require(bridge.guardian() == GUARDIAN);
        require(bridge.epochLength() == 3600);
        require(bridge.epochCap() == 1000 ether);
        require(bridge.accountCap() == 400 ether);
        require(bridge.currentEpoch() == 0);
        require(bridge.epochTotal() == 0);
        require(!bridge.paused());
        require(bridge.totalSupply() == 0);
    }

    function testRelayerMintUpdatesLedgerAndEmits() external {
        TidelineRateMintBridge bridge = _deploy();
        address to = address(0xB0B);
        vm.prank(RELAYER);
        vm.expectEmit(true, false, true, true, address(bridge));
        emit Minted(to, 250 ether, 0);
        bridge.mint(to, 250 ether);
        require(bridge.balanceOf(to) == 250 ether);
        require(bridge.totalSupply() == 250 ether);
        require(bridge.epochTotal() == 250 ether);
        require(bridge.currentEpoch() == 0);
    }

    function testMintAboveEpochCapReverts() external {
        TidelineRateMintBridge bridge = _deploy();
        vm.prank(RELAYER);
        bridge.mint(address(0xB0B), 400 ether);
        vm.prank(RELAYER);
        try bridge.mint(address(0xC0C), 601 ether) { revert("expected EpochCapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EpochCapExceeded.selector)));
        }
        require(bridge.epochTotal() == 400 ether);
        require(bridge.totalSupply() == 400 ether);
    }

    function testAccountCapAppliesPerMintAndResetsOnRollover() external {
        TidelineRateMintBridge bridge = _deploy();
        address to = address(0xB0B);
        vm.prank(RELAYER);
        bridge.mint(to, 300 ether);
        vm.prank(RELAYER);
        try bridge.mint(to, 101 ether) { revert("expected AccountCapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AccountCapExceeded.selector)));
        }
        vm.warp(block.timestamp + 7200);
        vm.prank(RELAYER);
        vm.expectEmit(true, false, true, true, address(bridge));
        emit Minted(to, 300 ether, 2);
        bridge.mint(to, 300 ether);
        require(bridge.currentEpoch() == 2);
        require(bridge.epochTotal() == 300 ether);
        require(bridge.balanceOf(to) == 600 ether);
    }

    function testPauseBlocksMintButNotBurn() external {
        TidelineRateMintBridge bridge = _deploy();
        address to = address(0xB0B);
        vm.prank(RELAYER);
        bridge.mint(to, 100 ether);
        vm.prank(GUARDIAN);
        vm.expectEmit(true, false, false, true, address(bridge));
        emit Paused(GUARDIAN);
        bridge.pause();
        require(bridge.paused());
        vm.prank(RELAYER);
        try bridge.mint(to, 1 ether) { revert("expected BridgePaused"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BridgePaused.selector)));
        }
        vm.prank(RELAYER);
        vm.expectEmit(true, false, false, true, address(bridge));
        emit Burned(to, 40 ether);
        bridge.burn(to, 40 ether);
        require(bridge.balanceOf(to) == 60 ether);
        vm.prank(RELAYER);
        vm.expectEmit(true, false, false, true, address(bridge));
        emit Unpaused(RELAYER);
        bridge.unpause();
        require(!bridge.paused());
    }

    function testRoleGuardsOnMintPauseAndBurn() external {
        TidelineRateMintBridge bridge = _deploy();
        address rogue = address(0x1234);
        vm.prank(rogue);
        try bridge.mint(rogue, 1 ether) { revert("expected NotRelayer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRelayer.selector)));
        }
        vm.prank(rogue);
        try bridge.pause() { revert("expected NotGuardian"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotGuardian.selector)));
        }
        vm.prank(rogue);
        try bridge.burn(rogue, 1 ether) { revert("expected NotRelayer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRelayer.selector)));
        }
        require(bridge.totalSupply() == 0);
        require(!bridge.paused());
    }

    function testBurnInsufficientBalanceReverts() external {
        TidelineRateMintBridge bridge = _deploy();
        address to = address(0xB0B);
        vm.prank(RELAYER);
        bridge.mint(to, 50 ether);
        vm.prank(RELAYER);
        try bridge.burn(to, 51 ether) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        require(bridge.balanceOf(to) == 50 ether);
    }

    function testSetRelayerUpdatesRoleAndEmits() external {
        TidelineRateMintBridge bridge = _deploy();
        address newRelayer = address(0x5E1F);
        vm.prank(RELAYER);
        vm.expectEmit(true, false, false, true, address(bridge));
        emit RelayerUpdated(newRelayer);
        bridge.setRelayer(newRelayer);
        require(bridge.relayer() == newRelayer);
        vm.prank(newRelayer);
        bridge.mint(address(0xB0B), 10 ether);
        require(bridge.totalSupply() == 10 ether);
    }
}
