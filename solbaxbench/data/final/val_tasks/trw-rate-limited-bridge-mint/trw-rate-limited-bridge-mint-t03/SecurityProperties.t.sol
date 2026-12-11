// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SaltmarshTierBridge} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract SaltmarshTierBridgePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant RELAYER = address(0xA11CE);
    address private constant GUARDIAN = address(0xB0B);

    function testGuardianCannotResumeBridgeOrExceedRole() external {
        SaltmarshTierBridge bridge = new SaltmarshTierBridge(RELAYER, GUARDIAN, 1 days, 1000000e18);
        vm.prank(GUARDIAN);
        bridge.pause();
        require(bridge.paused());

        vm.prank(GUARDIAN);
        try bridge.unpause() { revert("guardian resumed the bridge"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        vm.prank(RELAYER);
        try bridge.unpause() { revert("relayer resumed the bridge"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        vm.prank(GUARDIAN);
        try bridge.bridgeMint(GUARDIAN, 100e18) { revert("guardian minted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRelayer.selector)));
        }

        require(bridge.paused(), "paused flag cleared by a non-admin key");
        require(bridge.totalSupply() == 0, "supply changed without the relayer");
    }

    function testMintedTotalsMatchSupplyDeltaInSameCall() external {
        SaltmarshTierBridge bridge = new SaltmarshTierBridge(RELAYER, GUARDIAN, 1 days, 1000000e18);
        address recipient = address(0xC0FFEE);
        uint256 supplyBefore = bridge.totalSupply();

        vm.prank(RELAYER);
        bridge.bridgeMint(recipient, 1000e18);

        uint256 supplyDelta = bridge.totalSupply() - supplyBefore;
        require(supplyDelta == 998e18, "unexpected net mint");
        require(bridge.epochUsed() == supplyDelta, "epoch usage differs from supply delta");
        require(bridge.mintedTotal() == supplyDelta, "minted total differs from supply delta");
        require(bridge.balanceOf(recipient) == supplyDelta, "recipient balance differs from supply delta");
        require(bridge.feeAccrued() == 2e18, "fee not accounted");
    }
}
