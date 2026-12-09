// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FerngateVersionedProxy} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
}

contract FerngateVersionedProxyPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant ADMIN = address(0xA11CE);
    address private constant PROPOSER = address(0xB0B5);
    address private constant OUTSIDER = address(0xC0FFEE);

    function _deploy() private returns (FerngateVersionedProxy vault) {
        vault = new FerngateVersionedProxy(ADMIN, PROPOSER, 1000);
    }

    function testOutsiderCannotCompleteOthersProposal() external {
        FerngateVersionedProxy vault = _deploy();
        address impl = address(0x1111);
        vm.prank(PROPOSER);
        vault.proposeUpgrade(impl);
        vm.prank(OUTSIDER);
        try vault.acceptUpgrade() {
            revert("only the proposer or the admin may complete an upgrade");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAuthorized.selector)));
        }
        require(vault.acceptedVersion() == 0, "version must not advance");
        require(vault.currentImplementation() == address(0), "implementation must not change");
        require(vault.pendingImplementation() == impl, "pending proposal must survive");
    }

    function testPastVersionScheduleIsRefused() external {
        FerngateVersionedProxy vault = _deploy();
        address impl = address(0x2222);
        vm.prank(PROPOSER);
        vault.proposeUpgrade(impl);
        vm.prank(PROPOSER);
        vault.acceptUpgrade();
        vm.prank(ADMIN);
        vault.initialize(1, [uint256(100), uint256(1000)], [uint256(500), uint256(300), uint256(100)]);
        vm.prank(ADMIN);
        try vault.initialize(0, [uint256(100), uint256(1000)], [uint256(500), uint256(300), uint256(100)]) {
            revert("an initialisation for a past version is refused");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.VersionMismatch.selector)));
        }
        require(vault.initialisedVersion() == 1, "initialised version must stay current");
    }

    function testPendingUpgradeExpires() external {
        FerngateVersionedProxy vault = _deploy();
        address impl = address(0x3333);
        vm.prank(PROPOSER);
        vault.proposeUpgrade(impl);
        vm.warp(block.timestamp + 1001);
        vm.prank(PROPOSER);
        try vault.acceptUpgrade() {
            revert("a pending upgrade expires");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UpgradeExpired.selector)));
        }
        require(vault.acceptedVersion() == 0, "expired upgrade must not complete");
        require(vault.currentImplementation() == address(0), "expired upgrade must not install");
    }
}
