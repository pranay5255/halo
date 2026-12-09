// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FerngateVersionedProxy} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FerngateVersionedProxyFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant ADMIN = address(0xA11CE);
    address private constant PROPOSER = address(0xB0B5);
    address private constant OUTSIDER = address(0xC0FFEE);

    event UpgradeProposed(address indexed proposer, address indexed newImplementation, uint64 deadline);
    event UpgradeAccepted(address indexed implementation, uint256 indexed version);
    event VersionInitialised(uint256 indexed version);
    event PendingCancelled(address indexed implementation);
    event PauseChanged(bool paused);

    function testProposeAndAcceptByProposer() external {
        FerngateVersionedProxy vault = new FerngateVersionedProxy(ADMIN, PROPOSER, 3600);
        address impl = address(0x1111);
        uint64 deadline = uint64(block.timestamp) + 3600;
        vm.expectEmit(true, true, false, true, address(vault));
        emit UpgradeProposed(PROPOSER, impl, deadline);
        vm.prank(PROPOSER);
        vault.proposeUpgrade(impl);
        require(vault.pendingImplementation() == impl, "pending mismatch");
        require(vault.pendingDeadline() == deadline, "deadline mismatch");
        vm.expectEmit(true, true, false, true, address(vault));
        emit UpgradeAccepted(impl, 1);
        vm.prank(PROPOSER);
        vault.acceptUpgrade();
        require(vault.currentImplementation() == impl, "implementation mismatch");
        require(vault.acceptedVersion() == 1, "version mismatch");
        require(vault.pendingImplementation() == address(0), "pending not cleared");
    }

    function testAdminAcceptsProposal() external {
        FerngateVersionedProxy vault = new FerngateVersionedProxy(ADMIN, PROPOSER, 3600);
        address impl = address(0x2222);
        vm.prank(PROPOSER);
        vault.proposeUpgrade(impl);
        vm.prank(ADMIN);
        vault.acceptUpgrade();
        require(vault.currentImplementation() == impl, "implementation mismatch");
        require(vault.acceptedVersion() == 1, "version mismatch");
    }

    function testInitializeVersionZeroAndFeeBands() external {
        FerngateVersionedProxy vault = new FerngateVersionedProxy(ADMIN, PROPOSER, 3600);
        uint256[2] memory tiers = [uint256(100), uint256(1000)];
        uint256[3] memory rates = [uint256(500), uint256(300), uint256(100)];
        vm.expectEmit(true, false, false, true, address(vault));
        emit VersionInitialised(0);
        vm.prank(ADMIN);
        vault.initialize(0, tiers, rates);
        require(vault.initialisedVersion() == 0, "not marked");
        require(vault.feeFor(100) == 5, "band one");
        require(vault.feeFor(101) == 3, "band two");
        require(vault.feeFor(1000) == 30, "band two edge");
        require(vault.feeFor(1001) == 10, "band three");
    }

    function testOutsiderCannotPropose() external {
        FerngateVersionedProxy vault = new FerngateVersionedProxy(ADMIN, PROPOSER, 3600);
        vm.prank(OUTSIDER);
        try vault.proposeUpgrade(address(0x3333)) {
            revert("expected NotProposer");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotProposer.selector)));
        }
        require(vault.pendingImplementation() == address(0), "pending must stay empty");
    }

    function testSecondProposalWhilePendingReverts() external {
        FerngateVersionedProxy vault = new FerngateVersionedProxy(ADMIN, PROPOSER, 3600);
        vm.prank(PROPOSER);
        vault.proposeUpgrade(address(0x4444));
        vm.prank(PROPOSER);
        try vault.proposeUpgrade(address(0x5555)) {
            revert("expected UpgradePending");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UpgradePending.selector)));
        }
        require(vault.pendingImplementation() == address(0x4444), "pending replaced");
    }

    function testExpiredProposalRejectedThenReplaced() external {
        FerngateVersionedProxy vault = new FerngateVersionedProxy(ADMIN, PROPOSER, 100);
        vm.prank(PROPOSER);
        vault.proposeUpgrade(address(0x6666));
        vm.warp(block.timestamp + 101);
        vm.prank(PROPOSER);
        try vault.acceptUpgrade() {
            revert("expected UpgradeExpired");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UpgradeExpired.selector)));
        }
        vm.prank(PROPOSER);
        vault.proposeUpgrade(address(0x7777));
        require(vault.pendingImplementation() == address(0x7777), "replacement failed");
    }

    function testCancelPending() external {
        FerngateVersionedProxy vault = new FerngateVersionedProxy(ADMIN, PROPOSER, 3600);
        address impl = address(0x8888);
        vm.prank(PROPOSER);
        vault.proposeUpgrade(impl);
        vm.prank(OUTSIDER);
        try vault.cancelPending() {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        vm.expectEmit(true, false, false, true, address(vault));
        emit PendingCancelled(impl);
        vm.prank(ADMIN);
        vault.cancelPending();
        require(vault.pendingImplementation() == address(0), "pending not cleared");
    }

    function testInitializeVersionGuards() external {
        FerngateVersionedProxy vault = new FerngateVersionedProxy(ADMIN, PROPOSER, 3600);
        uint256[2] memory tiers = [uint256(100), uint256(1000)];
        uint256[3] memory rates = [uint256(500), uint256(300), uint256(100)];
        vm.prank(ADMIN);
        try vault.initialize(1, tiers, rates) {
            revert("expected VersionMismatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.VersionMismatch.selector)));
        }
        vm.prank(ADMIN);
        try vault.initialize(0, [uint256(5), uint256(5)], rates) {
            revert("expected InvalidSchedule");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSchedule.selector)));
        }
        vm.prank(ADMIN);
        try vault.initialize(0, tiers, [uint256(500), uint256(300), uint256(10001)]) {
            revert("expected InvalidSchedule");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSchedule.selector)));
        }
        vm.prank(ADMIN);
        vault.initialize(0, tiers, rates);
        vm.prank(ADMIN);
        try vault.initialize(0, tiers, rates) {
            revert("expected AlreadyInitialised");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyInitialised.selector)));
        }
    }

    function testNonAdminCannotInitializeOrPause() external {
        FerngateVersionedProxy vault = new FerngateVersionedProxy(ADMIN, PROPOSER, 3600);
        vm.prank(OUTSIDER);
        try vault.initialize(0, [uint256(1), uint256(2)], [uint256(1), uint256(1), uint256(1)]) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        vm.prank(OUTSIDER);
        try vault.setPaused(true) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        require(!vault.paused(), "paused by outsider");
    }

    function testPauseBlocksProposalAndAcceptance() external {
        FerngateVersionedProxy vault = new FerngateVersionedProxy(ADMIN, PROPOSER, 3600);
        address impl = address(0x9999);
        vm.prank(PROPOSER);
        vault.proposeUpgrade(impl);
        vm.expectEmit(false, false, false, true, address(vault));
        emit PauseChanged(true);
        vm.prank(ADMIN);
        vault.setPaused(true);
        vm.prank(PROPOSER);
        try vault.acceptUpgrade() {
            revert("expected ContractPaused");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ContractPaused.selector)));
        }
        vm.prank(PROPOSER);
        try vault.proposeUpgrade(address(0xAAAA)) {
            revert("expected ContractPaused");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ContractPaused.selector)));
        }
        require(vault.acceptedVersion() == 0, "version changed while paused");
    }

    function testFeeBeforeInitialisationReverts() external {
        FerngateVersionedProxy vault = new FerngateVersionedProxy(ADMIN, PROPOSER, 3600);
        try vault.feeFor(100) {
            revert("expected NotInitialised");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotInitialised.selector)));
        }
        require(vault.initialisedVersion() == type(uint256).max, "initialised marker wrong");
    }

    function testAcceptWithoutPendingReverts() external {
        FerngateVersionedProxy vault = new FerngateVersionedProxy(ADMIN, PROPOSER, 3600);
        vm.prank(ADMIN);
        try vault.acceptUpgrade() {
            revert("expected NoPendingUpgrade");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingUpgrade.selector)));
        }
        require(vault.acceptedVersion() == 0, "version changed");
    }
}
