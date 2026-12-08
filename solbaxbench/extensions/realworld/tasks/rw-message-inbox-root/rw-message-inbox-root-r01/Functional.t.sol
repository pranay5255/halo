// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SorrelRootInbox} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract SorrelRootInboxFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Initialized(bytes32 indexed root, address indexed updater);
    event RootUpdated(bytes32 indexed oldRoot, bytes32 indexed newRoot);
    event MessageDispatched(uint256 indexed messageId, address indexed sender, address indexed recipient, uint256 amount);

    function _leaf(address recipient, uint256 amount) private pure returns (bytes32) {
        return keccak256(abi.encode(recipient, amount));
    }

    function testSubmitValidMessageDispatchesEthAndEmits() external {
        address recipient = address(0xA11CE);
        uint256 amount = 1 ether;
        bytes32 root = _leaf(recipient, amount);
        SorrelRootInbox inbox = new SorrelRootInbox(root, address(this), 10 ether);
        vm.deal(address(inbox), 5 ether);
        vm.deal(recipient, 0);

        vm.expectEmit(true, true, true, true, address(inbox));
        emit MessageDispatched(0, address(this), recipient, amount);
        bytes32[] memory proof = new bytes32[](0);
        uint256 id = inbox.submit(proof, recipient, amount);

        require(id == 0);
        require(recipient.balance == amount);
        require(address(inbox).balance == 4 ether);
        require(inbox.contributed(address(this)) == amount);
        require(inbox.messageCount() == 1);
        require(inbox.root() == root);
        require(inbox.updater() == address(this));
        require(inbox.capPerAccount() == 10 ether);
    }

    function testMultipleMessagesIncrementIdsAndContributions() external {
        address recipient = address(0xB0B);
        uint256 amount = 1 ether;
        bytes32 root = _leaf(recipient, amount);
        SorrelRootInbox inbox = new SorrelRootInbox(root, address(this), 10 ether);
        vm.deal(address(inbox), 5 ether);
        bytes32[] memory proof = new bytes32[](0);

        uint256 first = inbox.submit(proof, recipient, amount);
        uint256 second = inbox.submit(proof, recipient, amount);

        require(first == 0);
        require(second == 1);
        require(inbox.messageCount() == 2);
        require(inbox.contributed(address(this)) == 2 ether);
        require(recipient.balance == 2 ether);
    }

    function testUpdaterCanReplaceRootAndEmits() external {
        address recipient = address(0xC3C);
        bytes32 root = _leaf(recipient, 1 ether);
        SorrelRootInbox inbox = new SorrelRootInbox(root, address(this), 10 ether);
        bytes32 newRoot = keccak256("new committed root");

        vm.expectEmit(true, true, false, false, address(inbox));
        emit RootUpdated(root, newRoot);
        inbox.updateRoot(newRoot);

        require(inbox.root() == newRoot);
    }

    function testNonUpdaterCannotReplaceRoot() external {
        address recipient = address(0xD4D);
        bytes32 root = _leaf(recipient, 1 ether);
        SorrelRootInbox inbox = new SorrelRootInbox(root, address(this), 10 ether);
        address stranger = address(0x57A);

        vm.prank(stranger);
        try inbox.updateRoot(keccak256("evil")) { revert("expected NotUpdater"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotUpdater.selector)));
        }
        require(inbox.root() == root);
    }

    function testInvalidProofReverts() external {
        address recipient = address(0xE5E);
        bytes32 root = _leaf(recipient, 1 ether);
        SorrelRootInbox inbox = new SorrelRootInbox(root, address(this), 10 ether);
        vm.deal(address(inbox), 5 ether);
        bytes32[] memory proof = new bytes32[](0);

        try inbox.submit(proof, address(0xF6F), 1 ether) { revert("expected InvalidProof"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidProof.selector)));
        }
        require(inbox.messageCount() == 0);
        require(inbox.contributed(address(this)) == 0);
        require(address(inbox).balance == 5 ether);
    }

    function testZeroAmountReverts() external {
        address recipient = address(0xA7A);
        bytes32 root = _leaf(recipient, 1 ether);
        SorrelRootInbox inbox = new SorrelRootInbox(root, address(this), 10 ether);
        vm.deal(address(inbox), 5 ether);
        bytes32[] memory proof = new bytes32[](0);

        try inbox.submit(proof, recipient, 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(inbox.messageCount() == 0);
    }

    function testCapExceededRevertsAndLeavesStateUnchanged() external {
        address recipient = address(0xC8C);
        uint256 amount = 1 ether;
        bytes32 root = _leaf(recipient, amount);
        SorrelRootInbox inbox = new SorrelRootInbox(root, address(this), 2 ether);
        vm.deal(address(inbox), 5 ether);
        bytes32[] memory proof = new bytes32[](0);

        inbox.submit(proof, recipient, amount);
        inbox.submit(proof, recipient, amount);

        try inbox.submit(proof, recipient, amount) { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector)));
        }
        require(inbox.contributed(address(this)) == 2 ether);
        require(inbox.messageCount() == 2);
        require(recipient.balance == 2 ether);
        require(address(inbox).balance == 3 ether);
    }

    function testZeroRootConstructorReverts() external {
        try new SorrelRootInbox(bytes32(0), address(this), 1 ether) { revert("expected ZeroRoot"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroRoot.selector)));
        }
    }
}
