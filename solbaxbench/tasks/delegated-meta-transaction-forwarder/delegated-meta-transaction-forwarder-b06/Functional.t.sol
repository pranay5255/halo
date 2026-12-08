// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AuroraBatchRelay} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract AuroraBatchRelayFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant SIGNER_KEY = 0xA11CE;
    uint256 private constant CURVE_HALF = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;
    uint256 private constant CURVE_ORDER = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    event EntryExecuted(address indexed recipient, uint256 amount, uint256 nonce);
    event BatchExecuted(uint256 count);

    function _relay() internal returns (AuroraBatchRelay relay) {
        relay = new AuroraBatchRelay(vm.addr(SIGNER_KEY));
        vm.deal(address(relay), 10 ether);
    }

    function _digest(
        AuroraBatchRelay relay,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) internal view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(relay), recipient, amount, nonce, deadline));
    }

    function _ethSigned(bytes32 digest) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
    }

    function _sig(
        AuroraBatchRelay relay,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) internal returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNER_KEY, _ethSigned(_digest(relay, recipient, amount, nonce, deadline)));
        if (uint256(s) > CURVE_HALF) {
            s = bytes32(CURVE_ORDER - uint256(s));
            v = v == 27 ? 28 : 27;
        }
        return abi.encodePacked(r, s, v);
    }

    function _batch(
        AuroraBatchRelay relay,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline,
        bytes memory sig
    ) internal {
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        uint256[] memory nonces = new uint256[](1);
        uint256[] memory deadlines = new uint256[](1);
        bytes[] memory sigs = new bytes[](1);
        recipients[0] = recipient;
        amounts[0] = amount;
        nonces[0] = nonce;
        deadlines[0] = deadline;
        sigs[0] = sig;
        relay.executeBatch(recipients, amounts, nonces, deadlines, sigs);
    }

    function testBatchPaysAllRecipientsAndEmits() external {
        AuroraBatchRelay relay = _relay();
        address a = address(0xA1);
        address b = address(0xB2);
        address c = address(0xC3);
        uint256 deadline = block.timestamp + 1 days;

        address[] memory recipients = new address[](3);
        uint256[] memory amounts = new uint256[](3);
        uint256[] memory nonces = new uint256[](3);
        uint256[] memory deadlines = new uint256[](3);
        bytes[] memory sigs = new bytes[](3);
        recipients[0] = a; recipients[1] = b; recipients[2] = c;
        amounts[0] = 1 ether; amounts[1] = 2 ether; amounts[2] = 3 ether;
        nonces[0] = 0; nonces[1] = 0; nonces[2] = 0;
        deadlines[0] = deadline; deadlines[1] = deadline; deadlines[2] = deadline;
        sigs[0] = _sig(relay, a, 1 ether, 0, deadline);
        sigs[1] = _sig(relay, b, 2 ether, 0, deadline);
        sigs[2] = _sig(relay, c, 3 ether, 0, deadline);

        vm.expectEmit(true, false, false, true, address(relay));
        emit EntryExecuted(a, 1 ether, 0);
        vm.expectEmit(true, false, false, true, address(relay));
        emit EntryExecuted(b, 2 ether, 0);
        vm.expectEmit(true, false, false, true, address(relay));
        emit EntryExecuted(c, 3 ether, 0);
        vm.expectEmit(false, false, false, true, address(relay));
        emit BatchExecuted(3);
        relay.executeBatch(recipients, amounts, nonces, deadlines, sigs);

        require(a.balance == 1 ether);
        require(b.balance == 2 ether);
        require(c.balance == 3 ether);
        require(address(relay).balance == 4 ether);
        require(relay.nextNonce(a) == 1);
        require(relay.nextNonce(b) == 1);
        require(relay.nextNonce(c) == 1);
    }

    function testSignerAndInitialNonces() external {
        AuroraBatchRelay relay = _relay();
        require(relay.signer() == vm.addr(SIGNER_KEY));
        require(relay.nextNonce(address(0xA1)) == 0);
    }

    function testLengthMismatchReverts() external {
        AuroraBatchRelay relay = _relay();
        address[] memory recipients = new address[](2);
        uint256[] memory amounts = new uint256[](1);
        uint256[] memory nonces = new uint256[](2);
        uint256[] memory deadlines = new uint256[](2);
        bytes[] memory sigs = new bytes[](2);
        recipients[0] = address(0xA1);
        recipients[1] = address(0xB2);
        amounts[0] = 1 ether;
        nonces[0] = 0; nonces[1] = 0;
        deadlines[0] = block.timestamp + 1; deadlines[1] = block.timestamp + 1;
        sigs[0] = new bytes(65); sigs[1] = new bytes(65);
        try relay.executeBatch(recipients, amounts, nonces, deadlines, sigs) { revert("expected LengthMismatch"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)));
        }
    }

    function testExpiredEntryReverts() external {
        AuroraBatchRelay relay = _relay();
        address recipient = address(0xA1);
        uint256 deadline = block.timestamp - 1;
        bytes memory sig = _sig(relay, recipient, 1 ether, 0, deadline);
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        uint256[] memory nonces = new uint256[](1);
        uint256[] memory deadlines = new uint256[](1);
        bytes[] memory sigs = new bytes[](1);
        recipients[0] = recipient;
        amounts[0] = 1 ether;
        nonces[0] = 0;
        deadlines[0] = deadline;
        sigs[0] = sig;
        try relay.executeBatch(recipients, amounts, nonces, deadlines, sigs) { revert("expected Expired"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Expired.selector)));
        }
        require(relay.nextNonce(recipient) == 0);
        require(recipient.balance == 0);
    }

    function testWrongNonceReverts() external {
        AuroraBatchRelay relay = _relay();
        address recipient = address(0xA1);
        uint256 deadline = block.timestamp + 1 days;
        bytes memory sig = _sig(relay, recipient, 1 ether, 5, deadline);
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        uint256[] memory nonces = new uint256[](1);
        uint256[] memory deadlines = new uint256[](1);
        bytes[] memory sigs = new bytes[](1);
        recipients[0] = recipient;
        amounts[0] = 1 ether;
        nonces[0] = 5;
        deadlines[0] = deadline;
        sigs[0] = sig;
        try relay.executeBatch(recipients, amounts, nonces, deadlines, sigs) { revert("expected AlreadyUsedNonce"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyUsedNonce.selector)));
        }
    }

    function testWrongSignerReverts() external {
        AuroraBatchRelay relay = _relay();
        address recipient = address(0xA1);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 ethSigned = _ethSigned(_digest(relay, recipient, 1 ether, 0, deadline));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(0xDEAD, ethSigned);
        bytes memory sig = abi.encodePacked(r, s, v);
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        uint256[] memory nonces = new uint256[](1);
        uint256[] memory deadlines = new uint256[](1);
        bytes[] memory sigs = new bytes[](1);
        recipients[0] = recipient;
        amounts[0] = 1 ether;
        nonces[0] = 0;
        deadlines[0] = deadline;
        sigs[0] = sig;
        try relay.executeBatch(recipients, amounts, nonces, deadlines, sigs) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
        require(relay.nextNonce(recipient) == 0);
    }

    function testShortSignatureReverts() external {
        AuroraBatchRelay relay = _relay();
        address recipient = address(0xA1);
        uint256 deadline = block.timestamp + 1 days;
        bytes memory sig = new bytes(64);
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        uint256[] memory nonces = new uint256[](1);
        uint256[] memory deadlines = new uint256[](1);
        bytes[] memory sigs = new bytes[](1);
        recipients[0] = recipient;
        amounts[0] = 1 ether;
        nonces[0] = 0;
        deadlines[0] = deadline;
        sigs[0] = sig;
        try relay.executeBatch(recipients, amounts, nonces, deadlines, sigs) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
    }

    function testInsufficientBalanceReverts() external {
        AuroraBatchRelay relay = _relay();
        address recipient = address(0xA1);
        uint256 deadline = block.timestamp + 1 days;
        bytes memory sig = _sig(relay, recipient, 20 ether, 0, deadline);
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        uint256[] memory nonces = new uint256[](1);
        uint256[] memory deadlines = new uint256[](1);
        bytes[] memory sigs = new bytes[](1);
        recipients[0] = recipient;
        amounts[0] = 20 ether;
        nonces[0] = 0;
        deadlines[0] = deadline;
        sigs[0] = sig;
        try relay.executeBatch(recipients, amounts, nonces, deadlines, sigs) { revert("expected InsufficientContractBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientContractBalance.selector)));
        }
        require(recipient.balance == 0);
        require(relay.nextNonce(recipient) == 0);
    }
}
