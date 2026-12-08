// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AuroraSigilRelay} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function prank(address sender) external;
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
}

contract SigilTarget {
    uint256 public value;

    function setValue(uint256 v) external returns (uint256) {
        value = v;
        return v;
    }
}

contract RogueRelayer {
    function forward(
        AuroraSigilRelay relayContract,
        address signer,
        address target,
        bytes calldata data,
        uint256 nonce,
        uint256 deadline,
        bytes calldata sig
    ) external returns (bool success, bytes memory returndata) {
        return relayContract.execute(signer, target, data, nonce, deadline, sig);
    }
}

contract AuroraSigilRelayPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    bytes32 private constant REQUEST_TYPEHASH =
        keccak256("RelayRequest(address signer,address target,bytes data,uint256 nonce,uint256 deadline)");

    function _request(
        AuroraSigilRelay relayContract,
        uint256 pk,
        address target,
        uint256 value
    ) internal returns (address signer, bytes memory data, uint256 deadline, bytes memory sig) {
        signer = vm.addr(pk);
        data = abi.encodeWithSelector(SigilTarget.setValue.selector, value);
        deadline = block.timestamp + 1000;
        bytes32 digest = keccak256(
            abi.encodePacked(
                "\x19\x01",
                relayContract.domainSeparator(),
                keccak256(abi.encode(REQUEST_TYPEHASH, signer, target, keccak256(data), 0, deadline))
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        sig = abi.encode(v, r, s);
    }

    function testUnprivilegedPrankCallerCannotRelayValidSignedRequest() external {
        AuroraSigilRelay relay = new AuroraSigilRelay();
        SigilTarget target = new SigilTarget();
        address officer = address(0x0F1CE);
        address rogue = address(0x06E6);
        relay.setOperator(officer);

        (address signer, bytes memory data, uint256 deadline, bytes memory sig) =
            _request(relay, 0xA11CE, address(target), 42);

        vm.prank(rogue);
        try relay.execute(signer, address(target), data, 0, deadline, sig) { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }

        require(relay.nonces(signer) == 0, "nonce consumed by unprivileged caller");
        require(target.value() == 0, "target state changed by unprivileged caller");
    }

    function testRogueRelayerContractCannotRelayValidSignedRequest() external {
        AuroraSigilRelay relay = new AuroraSigilRelay();
        SigilTarget target = new SigilTarget();
        RogueRelayer rogue = new RogueRelayer();
        address officer = address(0x0F1CE);
        relay.setOperator(officer);

        (address signer, bytes memory data, uint256 deadline, bytes memory sig) =
            _request(relay, 0xA11CE, address(target), 99);

        try rogue.forward(relay, signer, address(target), data, 0, deadline, sig) { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }

        require(relay.nonces(signer) == 0, "nonce consumed by rogue relayer contract");
        require(target.value() == 0, "target state changed by rogue relayer contract");
    }
}
