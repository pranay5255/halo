// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PalisadeBatchWallet} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract BatchTargetHelper {
    uint256 public hitCount;
    uint256 public lastValue;
    bytes32 public lastNote;

    function note(bytes32 value) external payable {
        hitCount += 1;
        lastValue += msg.value;
        lastNote = value;
    }
}

contract BatchTargetReverter {
    function alwaysRevert() external pure {
        revert("nope");
    }
}

contract PalisadeBatchWalletFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant KEY1 = 0xA11;
    uint256 private constant KEY2 = 0xB22;
    uint256 private constant KEY3 = 0xC33;

    event Funded(address indexed sender, uint256 amount);
    event EntryExecuted(uint256 indexed index, address indexed target, uint256 value, bytes payload);
    event BatchExecuted(uint256 indexed batchNonce, address indexed executor);

    function _signers() internal returns (address[] memory signers) {
        signers = new address[](3);
        signers[0] = vm.addr(KEY1);
        signers[1] = vm.addr(KEY2);
        signers[2] = vm.addr(KEY3);
    }

    function _wallet() internal returns (PalisadeBatchWallet wallet) {
        wallet = new PalisadeBatchWallet(_signers(), 2);
    }

    function _digest(
        PalisadeBatchWallet wallet,
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory payloads,
        uint256 batchNonce,
        uint256 deadline
    ) internal view returns (bytes32) {
        bytes32[] memory payloadHashes = new bytes32[](payloads.length);
        for (uint256 i = 0; i < payloads.length; i++) {
            payloadHashes[i] = keccak256(payloads[i]);
        }
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(wallet), batchNonce, deadline, targets, values, payloadHashes)
        );
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
    }

    function _sig(uint256 key, bytes32 ethSigned) internal returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, ethSigned);
        return abi.encodePacked(r, s, v);
    }

    function _twoSigs(
        PalisadeBatchWallet wallet,
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory payloads,
        uint256 batchNonce,
        uint256 deadline
    ) internal returns (bytes[] memory signatures) {
        bytes32 ethSigned = _digest(wallet, targets, values, payloads, batchNonce, deadline);
        signatures = new bytes[](2);
        signatures[0] = _sig(KEY1, ethSigned);
        signatures[1] = _sig(KEY2, ethSigned);
    }

    function testConstructorAndSignerViews() external {
        PalisadeBatchWallet wallet = _wallet();
        require(wallet.signerCount() == 3, "bad signer count");
        require(wallet.threshold() == 2, "bad threshold");
        require(wallet.isSigner(vm.addr(KEY1)), "missing signer1");
        require(wallet.isSigner(vm.addr(KEY2)), "missing signer2");
        require(wallet.isSigner(vm.addr(KEY3)), "missing signer3");
        require(!wallet.isSigner(address(0xBEEF)), "unexpected signer");
        require(!wallet.nonceConsumed(17), "nonce should start unused");
    }

    function testFundEmitsEvent() external {
        PalisadeBatchWallet wallet = _wallet();
        vm.deal(address(this), 3 ether);
        vm.expectEmit(true, false, false, true, address(wallet));
        emit Funded(address(this), 3 ether);
        wallet.fund{value: 3 ether}();
        require(address(wallet).balance == 3 ether, "funding failed");
    }

    function testExecuteBatchRunsTwoEntriesAndEmits() external {
        PalisadeBatchWallet wallet = _wallet();
        vm.deal(address(this), 5 ether);
        wallet.fund{value: 2 ether}();

        BatchTargetHelper first = new BatchTargetHelper();
        BatchTargetHelper second = new BatchTargetHelper();

        address[] memory targets = new address[](2);
        targets[0] = address(first);
        targets[1] = address(second);

        uint256[] memory values = new uint256[](2);
        values[0] = 0.4 ether;
        values[1] = 0.7 ether;

        bytes[] memory payloads = new bytes[](2);
        payloads[0] = abi.encodeWithSelector(BatchTargetHelper.note.selector, bytes32("alpha"));
        payloads[1] = abi.encodeWithSelector(BatchTargetHelper.note.selector, bytes32("beta"));

        uint256 nonce = 9;
        uint256 deadline = block.timestamp + 1 days;
        bytes[] memory signatures = _twoSigs(wallet, targets, values, payloads, nonce, deadline);

        vm.expectEmit(true, true, false, true, address(wallet));
        emit EntryExecuted(0, address(first), 0.4 ether, payloads[0]);
        vm.expectEmit(true, true, false, true, address(wallet));
        emit EntryExecuted(1, address(second), 0.7 ether, payloads[1]);
        vm.expectEmit(true, true, false, false, address(wallet));
        emit BatchExecuted(nonce, address(this));

        wallet.executeBatch(targets, values, payloads, nonce, deadline, signatures);

        require(first.hitCount() == 1, "first not hit");
        require(second.hitCount() == 1, "second not hit");
        require(first.lastValue() == 0.4 ether, "first bad value");
        require(second.lastValue() == 0.7 ether, "second bad value");
        require(first.lastNote() == bytes32("alpha"), "first bad note");
        require(second.lastNote() == bytes32("beta"), "second bad note");
        require(address(wallet).balance == 0.9 ether, "wallet balance wrong");
    }

    function testAnyExecutorCanSubmitApprovedBatch() external {
        PalisadeBatchWallet wallet = _wallet();
        vm.deal(address(this), 1 ether);
        wallet.fund{value: 1 ether}();

        BatchTargetHelper target = new BatchTargetHelper();
        address[] memory targets = new address[](1);
        targets[0] = address(target);
        uint256[] memory values = new uint256[](1);
        values[0] = 0.25 ether;
        bytes[] memory payloads = new bytes[](1);
        payloads[0] = abi.encodeWithSelector(BatchTargetHelper.note.selector, bytes32("open"));
        uint256 deadline = block.timestamp + 1 days;
        bytes[] memory signatures = _twoSigs(wallet, targets, values, payloads, 3, deadline);

        address outsider = address(0xCAFE);
        vm.prank(outsider);
        wallet.executeBatch(targets, values, payloads, 3, deadline, signatures);

        require(target.hitCount() == 1, "target not called");
        require(target.lastValue() == 0.25 ether, "value mismatch");
        require(address(wallet).balance == 0.75 ether, "wallet balance wrong");
    }

    function testExpiredBatchReverts() external {
        PalisadeBatchWallet wallet = _wallet();
        BatchTargetHelper target = new BatchTargetHelper();
        address[] memory targets = new address[](1);
        targets[0] = address(target);
        uint256[] memory values = new uint256[](1);
        values[0] = 0;
        bytes[] memory payloads = new bytes[](1);
        payloads[0] = abi.encodeWithSelector(BatchTargetHelper.note.selector, bytes32("late"));
        uint256 deadline = block.timestamp - 1;
        bytes[] memory signatures = _twoSigs(wallet, targets, values, payloads, 4, deadline);

        try wallet.executeBatch(targets, values, payloads, 4, deadline, signatures) {
            revert("expected Expired");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Expired.selector)),
                "wrong error"
            );
        }
    }

    function testLengthMismatchReverts() external {
        PalisadeBatchWallet wallet = _wallet();
        address[] memory targets = new address[](2);
        targets[0] = address(new BatchTargetHelper());
        targets[1] = address(new BatchTargetHelper());
        uint256[] memory values = new uint256[](1);
        values[0] = 0;
        bytes[] memory payloads = new bytes[](2);
        payloads[0] = abi.encodeWithSelector(BatchTargetHelper.note.selector, bytes32("a"));
        payloads[1] = abi.encodeWithSelector(BatchTargetHelper.note.selector, bytes32("b"));
        bytes[] memory signatures = new bytes[](2);

        try wallet.executeBatch(targets, values, payloads, 5, block.timestamp + 1 days, signatures) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)),
                "wrong error"
            );
        }
    }

    function testWrongApprovalCountReverts() external {
        PalisadeBatchWallet wallet = _wallet();
        BatchTargetHelper target = new BatchTargetHelper();
        address[] memory targets = new address[](1);
        targets[0] = address(target);
        uint256[] memory values = new uint256[](1);
        values[0] = 0;
        bytes[] memory payloads = new bytes[](1);
        payloads[0] = abi.encodeWithSelector(BatchTargetHelper.note.selector, bytes32("few"));
        uint256 deadline = block.timestamp + 1 days;
        bytes32 ethSigned = _digest(wallet, targets, values, payloads, 6, deadline);
        bytes[] memory signatures = new bytes[](1);
        signatures[0] = _sig(KEY1, ethSigned);

        try wallet.executeBatch(targets, values, payloads, 6, deadline, signatures) {
            revert("expected WrongApprovalCount");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.WrongApprovalCount.selector)),
                "wrong error"
            );
        }
    }

    function testDuplicateApprovalsRevert() external {
        PalisadeBatchWallet wallet = _wallet();
        BatchTargetHelper target = new BatchTargetHelper();
        address[] memory targets = new address[](1);
        targets[0] = address(target);
        uint256[] memory values = new uint256[](1);
        values[0] = 0;
        bytes[] memory payloads = new bytes[](1);
        payloads[0] = abi.encodeWithSelector(BatchTargetHelper.note.selector, bytes32("dup"));
        uint256 deadline = block.timestamp + 1 days;
        bytes32 ethSigned = _digest(wallet, targets, values, payloads, 7, deadline);
        bytes memory same = _sig(KEY1, ethSigned);
        bytes[] memory signatures = new bytes[](2);
        signatures[0] = same;
        signatures[1] = same;

        try wallet.executeBatch(targets, values, payloads, 7, deadline, signatures) {
            revert("expected InvalidApproval");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidApproval.selector)),
                "wrong error"
            );
        }
    }

    function testCallFailureRevertsWithIndex() external {
        PalisadeBatchWallet wallet = _wallet();
        BatchTargetHelper okTarget = new BatchTargetHelper();
        BatchTargetReverter badTarget = new BatchTargetReverter();

        address[] memory targets = new address[](2);
        targets[0] = address(okTarget);
        targets[1] = address(badTarget);
        uint256[] memory values = new uint256[](2);
        values[0] = 0;
        values[1] = 0;
        bytes[] memory payloads = new bytes[](2);
        payloads[0] = abi.encodeWithSelector(BatchTargetHelper.note.selector, bytes32("ok"));
        payloads[1] = abi.encodeWithSelector(BatchTargetReverter.alwaysRevert.selector);
        uint256 deadline = block.timestamp + 1 days;
        bytes[] memory signatures = _twoSigs(wallet, targets, values, payloads, 8, deadline);

        try wallet.executeBatch(targets, values, payloads, 8, deadline, signatures) {
            revert("expected CallFailed");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CallFailed.selector, 1)),
                "wrong error"
            );
        }
        require(okTarget.hitCount() == 0, "must roll back earlier call");
        require(!wallet.nonceConsumed(8), "failed tx must not persist state");
    }
}
