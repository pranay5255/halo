// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AuroraBatchRelay} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
}

contract AuroraBatchRelayPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant SIGNER_KEY = 0xA11CE;
    uint256 private constant CURVE_HALF = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;
    uint256 private constant CURVE_ORDER = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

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

    function callBatch(
        AuroraBatchRelay relay,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline,
        bytes memory sig
    ) external {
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

    function testMalleableHighSVariantIsRejected() external {
        AuroraBatchRelay relay = new AuroraBatchRelay(vm.addr(SIGNER_KEY));
        vm.deal(address(relay), 10 ether);
        address recipient = address(0xD1);
        uint256 amount = 1 ether;
        uint256 nonce = 0;
        uint256 deadline = block.timestamp + 1 days;

        bytes32 ethSigned = _ethSigned(_digest(relay, recipient, amount, nonce, deadline));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNER_KEY, ethSigned);
        if (uint256(s) > CURVE_HALF) {
            s = bytes32(CURVE_ORDER - uint256(s));
            v = v == 27 ? 28 : 27;
        }
        bytes32 sHigh = bytes32(CURVE_ORDER - uint256(s));
        uint8 vHigh = v == 27 ? 28 : 27;
        bytes memory malleable = abi.encodePacked(r, sHigh, vHigh);

        try this.callBatch(relay, recipient, amount, nonce, deadline, malleable) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)), "high-s accepted");
        }
        require(recipient.balance == 0, "malleable variant paid out");
        require(relay.nextNonce(recipient) == 0, "malleable variant consumed nonce");
        require(address(relay).balance == 10 ether, "contract balance changed");
    }

    function testCanonicalSignatureStillWorksOnce() external {
        AuroraBatchRelay relay = new AuroraBatchRelay(vm.addr(SIGNER_KEY));
        vm.deal(address(relay), 10 ether);
        address recipient = address(0xD2);
        uint256 amount = 2 ether;
        uint256 nonce = 0;
        uint256 deadline = block.timestamp + 1 days;

        bytes32 ethSigned = _ethSigned(_digest(relay, recipient, amount, nonce, deadline));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNER_KEY, ethSigned);
        if (uint256(s) > CURVE_HALF) {
            s = bytes32(CURVE_ORDER - uint256(s));
            v = v == 27 ? 28 : 27;
        }
        bytes memory sig = abi.encodePacked(r, s, v);
        this.callBatch(relay, recipient, amount, nonce, deadline, sig);
        require(recipient.balance == 2 ether);
        require(relay.nextNonce(recipient) == 1);

        try this.callBatch(relay, recipient, amount, nonce, deadline, sig) { revert("expected AlreadyUsedNonce"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyUsedNonce.selector)));
        }
        require(recipient.balance == 2 ether, "same entry paid twice");
        require(address(relay).balance == 8 ether);
    }
}
