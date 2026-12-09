// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SaltmarshTierBridge} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 newTimestamp) external;
}

contract SaltmarshTierBridgeFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant RELAYER = address(0xA11CE);
    address private constant GUARDIAN = address(0xB0B);

    event Minted(address indexed to, uint256 gross, uint256 fee, uint256 net, uint64 epoch);
    event Burned(address indexed from, uint256 amount);
    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Paused(address indexed by);
    event Unpaused(address indexed by);
    event EpochCapUpdated(uint256 cap);
    event RecipientCapUpdated(uint256 cap);
    event RelayerUpdated(address indexed relayer);
    event GuardianUpdated(address indexed guardian);

    function _deploy() private returns (SaltmarshTierBridge) {
        return new SaltmarshTierBridge(RELAYER, GUARDIAN, 1 days, 1000000e18);
    }

    function testConstructorStoresRolesAndCaps() external {
        SaltmarshTierBridge bridge = _deploy();
        require(bridge.admin() == address(this));
        require(bridge.relayer() == RELAYER);
        require(bridge.guardian() == GUARDIAN);
        require(bridge.epochLength() == 1 days);
        require(bridge.epochCap() == 1000000e18);
        require(bridge.recipientCap() == type(uint256).max);
        require(!bridge.paused());
        require(bridge.totalSupply() == 0);
    }

    function testLowTierMintAppliesFortyBpsFeeAndEmits() external {
        SaltmarshTierBridge bridge = _deploy();
        address recipient = address(0xC0FFEE);
        uint64 epoch = bridge.currentEpoch();
        vm.expectEmit(true, true, true, true, address(bridge));
        emit Minted(recipient, 500e18, 2e18, 498e18, epoch);
        vm.prank(RELAYER);
        bridge.bridgeMint(recipient, 500e18);
        require(bridge.balanceOf(recipient) == 498e18);
        require(bridge.totalSupply() == 498e18);
        require(bridge.mintedTotal() == 498e18);
        require(bridge.feeAccrued() == 2e18);
    }

    function testMidTierMintAppliesTwentyBpsFee() external {
        SaltmarshTierBridge bridge = _deploy();
        address recipient = address(0xC0FFEE);
        vm.prank(RELAYER);
        bridge.bridgeMint(recipient, 5000e18);
        require(bridge.balanceOf(recipient) == 4990e18);
        require(bridge.feeAccrued() == 10e18);
    }

    function testTopTierMintAppliesFiveBpsFee() external {
        SaltmarshTierBridge bridge = _deploy();
        address recipient = address(0xC0FFEE);
        vm.prank(RELAYER);
        bridge.bridgeMint(recipient, 20000e18);
        require(bridge.balanceOf(recipient) == 19990e18);
        require(bridge.feeAccrued() == 10e18);
    }

    function testNonRelayerCannotMint() external {
        SaltmarshTierBridge bridge = _deploy();
        vm.prank(address(0x06E6));
        try bridge.bridgeMint(address(0xC0FFEE), 100e18) { revert("expected NotRelayer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRelayer.selector)));
        }
        require(bridge.totalSupply() == 0);
    }

    function testGuardianPausesMintAndTransferButNotBurn() external {
        SaltmarshTierBridge bridge = _deploy();
        address recipient = address(0xC0FFEE);
        vm.prank(RELAYER);
        bridge.bridgeMint(recipient, 1000e18);
        vm.expectEmit(true, false, false, true, address(bridge));
        emit Paused(GUARDIAN);
        vm.prank(GUARDIAN);
        bridge.pause();
        require(bridge.paused());
        vm.prank(RELAYER);
        try bridge.bridgeMint(recipient, 100e18) { revert("expected BridgePaused"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BridgePaused.selector)));
        }
        vm.prank(recipient);
        try bridge.transfer(address(0x1234), 1e18) { revert("expected BridgePaused"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BridgePaused.selector)));
        }
        vm.prank(recipient);
        bridge.bridgeBurn(1e18);
        require(bridge.balanceOf(recipient) == 997e18);
    }

    function testAdminResumesBridgeAndMintWorksAgain() external {
        SaltmarshTierBridge bridge = _deploy();
        address recipient = address(0xC0FFEE);
        vm.prank(GUARDIAN);
        bridge.pause();
        require(bridge.paused());
        vm.expectEmit(true, false, false, true, address(bridge));
        emit Unpaused(address(this));
        bridge.unpause();
        require(!bridge.paused());
        vm.prank(RELAYER);
        bridge.bridgeMint(recipient, 100e18);
        require(bridge.balanceOf(recipient) == 99.6e18);
    }

    function testBurnReducesSupplyAndEmits() external {
        SaltmarshTierBridge bridge = _deploy();
        address recipient = address(0xC0FFEE);
        vm.prank(RELAYER);
        bridge.bridgeMint(recipient, 1000e18);
        uint256 supplyBefore = bridge.totalSupply();
        vm.expectEmit(true, false, false, true, address(bridge));
        emit Burned(recipient, 400e18);
        vm.prank(recipient);
        bridge.bridgeBurn(400e18);
        require(bridge.totalSupply() == supplyBefore - 400e18);
        require(bridge.burnedTotal() == 400e18);
        require(bridge.balanceOf(recipient) == 598e18);
    }

    function testBurnAboveBalanceReverts() external {
        SaltmarshTierBridge bridge = _deploy();
        address recipient = address(0xC0FFEE);
        vm.prank(RELAYER);
        bridge.bridgeMint(recipient, 100e18);
        vm.prank(recipient);
        try bridge.bridgeBurn(1000e18) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
    }

    function testEpochCapExceededReverts() external {
        SaltmarshTierBridge bridge = _deploy();
        vm.expectEmit(false, false, false, true, address(bridge));
        emit EpochCapUpdated(1000e18);
        bridge.setEpochCap(1000e18);
        vm.prank(RELAYER);
        try bridge.bridgeMint(address(0xC0FFEE), 5000e18) { revert("expected EpochCapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EpochCapExceeded.selector)));
        }
        require(bridge.totalSupply() == 0);
    }

    function testRecipientCapExceededReverts() external {
        SaltmarshTierBridge bridge = _deploy();
        vm.expectEmit(false, false, false, true, address(bridge));
        emit RecipientCapUpdated(600e18);
        bridge.setRecipientCap(600e18);
        vm.prank(RELAYER);
        try bridge.bridgeMint(address(0xC0FFEE), 1000e18) { revert("expected RecipientCapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RecipientCapExceeded.selector)));
        }
        require(bridge.totalSupply() == 0);
    }

    function testEpochRolloverResetsUsage() external {
        SaltmarshTierBridge bridge = _deploy();
        address recipient = address(0xC0FFEE);
        vm.prank(RELAYER);
        bridge.bridgeMint(recipient, 100e18);
        uint64 nextEpoch = bridge.currentEpoch() + 1;
        vm.warp(block.timestamp + 1 days);
        require(bridge.currentEpoch() == nextEpoch);
        require(bridge.epochUsed() == 0);
        require(bridge.recipientUsed(recipient) == 0);
        require(bridge.balanceOf(recipient) == 99.6e18);
    }

    function testAdminGuardsSettersAndZeroValues() external {
        SaltmarshTierBridge bridge = _deploy();
        vm.prank(address(0x06E6));
        try bridge.setRelayer(address(0x06E6)) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        vm.prank(address(0x06E6));
        try bridge.setEpochCap(1e18) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        try bridge.setRelayer(address(0)) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
        try bridge.setEpochCap(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(bridge.relayer() == RELAYER);
        require(bridge.epochCap() == 1000000e18);
    }

    function testPauseBoundariesAndRoleUpdates() external {
        SaltmarshTierBridge bridge = _deploy();
        vm.prank(RELAYER);
        try bridge.pause() { revert("expected NotGuardian"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotGuardian.selector)));
        }
        try bridge.unpause() { revert("expected NotPaused"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotPaused.selector)));
        }
        address newGuardian = address(0x5EED);
        vm.expectEmit(true, false, false, true, address(bridge));
        emit GuardianUpdated(newGuardian);
        bridge.setGuardian(newGuardian);
        require(bridge.guardian() == newGuardian);
        vm.prank(newGuardian);
        bridge.pause();
        vm.prank(newGuardian);
        try bridge.pause() { revert("expected AlreadyPaused"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyPaused.selector)));
        }
    }

    function testTransferMovesTokensAndEmits() external {
        SaltmarshTierBridge bridge = _deploy();
        address recipient = address(0xC0FFEE);
        address other = address(0x1234);
        vm.prank(RELAYER);
        bridge.bridgeMint(recipient, 1000e18);
        vm.expectEmit(true, true, false, true, address(bridge));
        emit Transfer(recipient, other, 100e18);
        vm.prank(recipient);
        bridge.transfer(other, 100e18);
        require(bridge.balanceOf(other) == 100e18);
        require(bridge.balanceOf(recipient) == 898e18);
        require(bridge.totalSupply() == 998e18);
    }
}
