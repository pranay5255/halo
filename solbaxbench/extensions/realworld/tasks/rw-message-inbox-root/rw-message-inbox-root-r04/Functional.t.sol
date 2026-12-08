// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {YarrowRootInbox} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract YarrowRootInboxFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Initialized(bytes32 indexed root, address indexed updater);
    event RootUpdateRequested(bytes32 indexed newRoot, uint256 eta);
    event RootActivated(bytes32 indexed root);
    event MessageDispatched(bytes32 indexed leaf, address indexed recipient, uint256 amount);

    bytes32 private constant LEAF = keccak256("yarrow-message-1");
    bytes32 private constant NEW_ROOT = keccak256("yarrow-root-2");
    address private constant UPDATER = address(0xA11CE);
    address private constant RECIPIENT = address(0xBEEF);

    function _init() private returns (YarrowRootInbox inbox) {
        inbox = new YarrowRootInbox();
        inbox.initialize(LEAF, UPDATER);
    }

    function _emptyProof() private pure returns (bytes32[] memory proof) {
        proof = new bytes32[](0);
    }

    function testInitializeStoresRootAndUpdaterAndEmits() external {
        YarrowRootInbox inbox = new YarrowRootInbox();
        vm.expectEmit(true, true, false, false, address(inbox));
        emit Initialized(LEAF, UPDATER);
        inbox.initialize(LEAF, UPDATER);
        require(inbox.root() == LEAF);
        require(inbox.updater() == UPDATER);
        require(inbox.delay() == 1 days);
        require(inbox.pendingRoot() == bytes32(0));
        require(inbox.pendingEta() == 0);
    }

    function testSubmitSingleLeafMessageDispatchesEthAndEmits() external {
        YarrowRootInbox inbox = _init();
        vm.deal(address(this), 1 ether);
        uint256 before = RECIPIENT.balance;
        vm.expectEmit(true, true, false, true, address(inbox));
        emit MessageDispatched(LEAF, RECIPIENT, 1 ether);
        inbox.submitMessage{value: 1 ether}(LEAF, _emptyProof(), RECIPIENT, 1 ether);
        require(inbox.isClaimed(LEAF));
        require(RECIPIENT.balance == before + 1 ether);
        require(address(inbox).balance == 0);
    }

    function testDuplicateLeafRevertsWithLeafAlreadyClaimed() external {
        YarrowRootInbox inbox = _init();
        vm.deal(address(this), 2 ether);
        inbox.submitMessage{value: 1 ether}(LEAF, _emptyProof(), RECIPIENT, 1 ether);
        try inbox.submitMessage{value: 1 ether}(LEAF, _emptyProof(), RECIPIENT, 1 ether) {
            revert("expected LeafAlreadyClaimed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LeafAlreadyClaimed.selector)));
        }
        require(inbox.isClaimed(LEAF));
        require(address(inbox).balance == 0);
    }

    function testInvalidProofReverts() external {
        YarrowRootInbox inbox = _init();
        bytes32 wrongLeaf = keccak256("yarrow-message-2");
        vm.deal(address(this), 1 ether);
        try inbox.submitMessage{value: 1 ether}(wrongLeaf, _emptyProof(), RECIPIENT, 1 ether) {
            revert("expected InvalidProof");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidProof.selector)));
        }
        require(!inbox.isClaimed(wrongLeaf));
        require(address(inbox).balance == 0);
    }

    function testZeroAmountAndValueMismatchRevert() external {
        YarrowRootInbox inbox = _init();
        vm.deal(address(this), 2 ether);
        try inbox.submitMessage(LEAF, _emptyProof(), RECIPIENT, 0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        try inbox.submitMessage{value: 1 ether}(LEAF, _emptyProof(), RECIPIENT, 2 ether) {
            revert("expected ValueMismatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ValueMismatch.selector)));
        }
        require(!inbox.isClaimed(LEAF));
    }

    function testNonUpdaterCannotRequestRootUpdate() external {
        YarrowRootInbox inbox = _init();
        vm.prank(address(this));
        try inbox.requestRootUpdate(NEW_ROOT) {
            revert("expected NotUpdater");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotUpdater.selector)));
        }
        require(inbox.pendingRoot() == bytes32(0));
    }

    function testRootUpdateRespectsTimelock() external {
        YarrowRootInbox inbox = _init();
        uint256 start = block.timestamp;
        vm.prank(UPDATER);
        vm.expectEmit(true, false, false, true, address(inbox));
        emit RootUpdateRequested(NEW_ROOT, start + 1 days);
        inbox.requestRootUpdate(NEW_ROOT);
        require(inbox.pendingRoot() == NEW_ROOT);
        require(inbox.pendingEta() == start + 1 days);

        try inbox.executeRootUpdate() {
            revert("expected DelayNotElapsed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DelayNotElapsed.selector)));
        }
        require(inbox.root() == LEAF);

        vm.warp(start + 1 days + 1);
        vm.expectEmit(true, false, false, false, address(inbox));
        emit RootActivated(NEW_ROOT);
        inbox.executeRootUpdate();
        require(inbox.root() == NEW_ROOT);
        require(inbox.pendingRoot() == bytes32(0));
        require(inbox.pendingEta() == 0);
    }

    function testExecuteWithoutPendingUpdateReverts() external {
        YarrowRootInbox inbox = _init();
        try inbox.executeRootUpdate() {
            revert("expected NoPendingUpdate");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingUpdate.selector)));
        }
    }
}
