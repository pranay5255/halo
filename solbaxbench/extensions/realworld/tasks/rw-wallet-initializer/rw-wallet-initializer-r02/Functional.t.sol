// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AlderQuorumWallet} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract CallTarget {
    uint256 public lastValue;
    uint256 public calls;
    bool public shouldRevert;

    function setShouldRevert(bool value) external {
        shouldRevert = value;
    }

    function doSomething(uint256 x) external payable returns (uint256) {
        if (shouldRevert) revert("target failed");
        lastValue = x;
        calls += 1;
        return x;
    }

    receive() external payable {}
}

contract AlderQuorumWalletFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Initialized(address indexed initializer, uint256 ownerCount, uint256 threshold);
    event Deposited(address indexed from, uint256 amount);
    event ExecutionRequested(uint256 indexed requestId, address indexed target, uint256 value, bytes data, address indexed requestedBy);
    event Executed(uint256 indexed requestId, address indexed target, uint256 value, bool success);

    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    function _initWallet() internal returns (AlderQuorumWallet) {
        AlderQuorumWallet wallet = new AlderQuorumWallet();
        address[] memory owners = new address[](2);
        owners[0] = ALICE;
        owners[1] = BOB;
        vm.prank(ALICE);
        wallet.initialize(owners, 2);
        return wallet;
    }

    function testInitializeRecordsOwnersThresholdAndEmits() external {
        AlderQuorumWallet wallet = new AlderQuorumWallet();
        address[] memory owners = new address[](2);
        owners[0] = ALICE;
        owners[1] = BOB;
        vm.expectEmit(true, false, false, true, address(wallet));
        emit Initialized(ALICE, 2, 2);
        vm.prank(ALICE);
        wallet.initialize(owners, 2);
        require(wallet.isOwner(ALICE));
        require(wallet.isOwner(BOB));
        require(!wallet.isOwner(address(0xCAFE)));
        require(wallet.threshold() == 2);
        address[] memory stored = wallet.getOwners();
        require(stored.length == 2);
        require(stored[0] == ALICE && stored[1] == BOB);
    }

    function testInitializeRejectsInvalidOwnerSets() external {
        AlderQuorumWallet wallet = new AlderQuorumWallet();
        address[] memory empty = new address[](0);
        try wallet.initialize(empty, 1) { revert("expected InvalidOwners"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOwners.selector)));
        }
        address[] memory withZero = new address[](1);
        withZero[0] = address(0);
        try wallet.initialize(withZero, 1) { revert("expected InvalidOwners"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOwners.selector)));
        }
        address[] memory dup = new address[](2);
        dup[0] = ALICE;
        dup[1] = ALICE;
        try wallet.initialize(dup, 1) { revert("expected InvalidOwners"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidOwners.selector)));
        }
        require(!wallet.isOwner(ALICE));
    }

    function testInitializeRejectsInvalidThresholds() external {
        AlderQuorumWallet wallet = new AlderQuorumWallet();
        address[] memory owners = new address[](2);
        owners[0] = ALICE;
        owners[1] = BOB;
        try wallet.initialize(owners, 0) { revert("expected InvalidThreshold"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidThreshold.selector)));
        }
        try wallet.initialize(owners, 3) { revert("expected InvalidThreshold"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidThreshold.selector)));
        }
    }

    function testDepositEmitsAndHoldsEth() external {
        AlderQuorumWallet wallet = _initWallet();
        vm.deal(ALICE, 5 ether);
        vm.expectEmit(true, false, false, true, address(wallet));
        emit Deposited(ALICE, 2 ether);
        vm.prank(ALICE);
        wallet.deposit{value: 2 ether}();
        require(address(wallet).balance == 2 ether);
    }

    function testRequestExecutionRecordsPendingStateAndEmits() external {
        AlderQuorumWallet wallet = _initWallet();
        CallTarget target = new CallTarget();
        bytes memory data = abi.encodeWithSignature("doSomething(uint256)", 42);
        vm.expectEmit(true, true, false, false, address(wallet));
        emit ExecutionRequested(1, address(target), 0, data, BOB);
        vm.prank(BOB);
        uint256 id = wallet.requestExecution(address(target), 0, data);
        require(id == 1);
        require(wallet.pendingCount() == 1);
        IContract.PendingRequest memory req = wallet.pendingRequest(1);
        require(req.target == address(target));
        require(req.value == 0);
        require(keccak256(req.data) == keccak256(data));
        require(req.requestedBy == BOB);
        require(!req.executed);
    }

    function testRequestExecutionRejectsNonOwnerAndZeroTarget() external {
        AlderQuorumWallet wallet = _initWallet();
        CallTarget target = new CallTarget();
        address stranger = address(0x57A4);
        vm.prank(stranger);
        try wallet.requestExecution(address(target), 0, "") { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }
        vm.prank(ALICE);
        try wallet.requestExecution(address(0), 0, "") { revert("expected InvalidTarget"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidTarget.selector)));
        }
        require(wallet.pendingCount() == 0);
    }

    function testExecuteRequestPerformsCallAndMarksExecuted() external {
        AlderQuorumWallet wallet = _initWallet();
        vm.deal(address(wallet), 0);
        vm.deal(ALICE, 3 ether);
        vm.prank(ALICE);
        wallet.deposit{value: 3 ether}();
        CallTarget target = new CallTarget();
        bytes memory data = abi.encodeWithSignature("doSomething(uint256)", 7);
        vm.prank(BOB);
        uint256 id = wallet.requestExecution(address(target), 1 ether, data);
        vm.expectEmit(true, true, false, true, address(wallet));
        emit Executed(id, address(target), 1 ether, true);
        vm.prank(ALICE);
        wallet.executeRequest(id);
        require(target.lastValue() == 7);
        require(target.calls() == 1);
        require(address(target).balance == 1 ether);
        require(address(wallet).balance == 2 ether);
        IContract.PendingRequest memory req = wallet.pendingRequest(id);
        require(req.executed);
    }

    function testExecuteRequestGuards() external {
        AlderQuorumWallet wallet = _initWallet();
        CallTarget target = new CallTarget();
        bytes memory data = abi.encodeWithSignature("doSomething(uint256)", 1);
        vm.prank(ALICE);
        uint256 id = wallet.requestExecution(address(target), 0, data);

        address stranger = address(0x57A4);
        vm.prank(stranger);
        try wallet.executeRequest(id) { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }

        vm.prank(ALICE);
        try wallet.executeRequest(0) { revert("expected UnknownRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownRequest.selector)));
        }
        vm.prank(ALICE);
        try wallet.executeRequest(99) { revert("expected UnknownRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownRequest.selector)));
        }
        vm.prank(ALICE);
        try wallet.pendingRequest(0) { revert("expected UnknownRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownRequest.selector)));
        }

        vm.prank(BOB);
        wallet.executeRequest(id);
        vm.prank(ALICE);
        try wallet.executeRequest(id) { revert("expected AlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyExecuted.selector)));
        }
        require(target.calls() == 1);
    }

    function testExecuteRequestRevertsWhenTargetCallFails() external {
        AlderQuorumWallet wallet = _initWallet();
        CallTarget target = new CallTarget();
        target.setShouldRevert(true);
        bytes memory data = abi.encodeWithSignature("doSomething(uint256)", 1);
        vm.prank(ALICE);
        uint256 id = wallet.requestExecution(address(target), 0, data);
        vm.prank(BOB);
        try wallet.executeRequest(id) { revert("expected CallFailed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CallFailed.selector)));
        }
    }
}
