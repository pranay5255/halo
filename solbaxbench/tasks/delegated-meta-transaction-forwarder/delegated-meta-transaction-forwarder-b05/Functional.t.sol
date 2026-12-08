// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AuroraSigilRelay} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function prank(address sender) external;
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract SigilTarget {
    uint256 public value;

    event ValueSet(address indexed caller, uint256 v);

    function setValue(uint256 v) external returns (uint256) {
        value = v;
        emit ValueSet(msg.sender, v);
        return v;
    }
}

contract AuroraSigilRelayFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    bytes32 private constant REQUEST_TYPEHASH =
        keccak256("RelayRequest(address signer,address target,bytes data,uint256 nonce,uint256 deadline)");

    event OperatorUpdated(address indexed account);
    event Forwarded(address indexed signer, address indexed target, uint256 nonce, bool success);

    function _digest(
        AuroraSigilRelay relay,
        address signer,
        address target,
        bytes memory data,
        uint256 nonce,
        uint256 deadline
    ) internal view returns (bytes32) {
        return keccak256(
            abi.encodePacked(
                "\x19\x01",
                relay.domainSeparator(),
                keccak256(abi.encode(REQUEST_TYPEHASH, signer, target, keccak256(data), nonce, deadline))
            )
        );
    }

    function _sign(uint256 pk, bytes32 digest) internal returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        return abi.encode(v, r, s);
    }

    function testAdminCanSetOperatorAndEmits() external {
        AuroraSigilRelay relay = new AuroraSigilRelay();
        address officer = address(0x0F1CE);
        require(relay.admin() == address(this));
        vm.expectEmit(true, false, false, true, address(relay));
        emit OperatorUpdated(officer);
        relay.setOperator(officer);
        require(relay.operator() == officer);
    }

    function testNonAdminCannotSetOperator() external {
        AuroraSigilRelay relay = new AuroraSigilRelay();
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try relay.setOperator(rogue) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        require(relay.operator() == address(0));
    }

    function testSetOperatorZeroAddressReverts() external {
        AuroraSigilRelay relay = new AuroraSigilRelay();
        try relay.setOperator(address(0)) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
    }

    function testOperatorExecutesSignedRequest() external {
        AuroraSigilRelay relay = new AuroraSigilRelay();
        SigilTarget target = new SigilTarget();
        address officer = address(0x0F1CE);
        uint256 pk = 0xA11CE;
        address signer = vm.addr(pk);
        relay.setOperator(officer);

        bytes memory data = abi.encodeWithSelector(SigilTarget.setValue.selector, 42);
        uint256 nonce = 0;
        uint256 deadline = block.timestamp + 1000;
        bytes32 digest = _digest(relay, signer, address(target), data, nonce, deadline);
        bytes memory sig = _sign(pk, digest);

        vm.expectEmit(true, true, false, true, address(relay));
        emit Forwarded(signer, address(target), nonce, true);
        vm.prank(officer);
        (bool ok, bytes memory ret) = relay.execute(signer, address(target), data, nonce, deadline, sig);
        require(ok, "forwarded call failed");
        require(abi.decode(ret, (uint256)) == 42);
        require(target.value() == 42);
        require(relay.nonces(signer) == 1);
    }

    function testSecondRequestUsesIncrementedNonce() external {
        AuroraSigilRelay relay = new AuroraSigilRelay();
        SigilTarget target = new SigilTarget();
        address officer = address(0x0F1CE);
        uint256 pk = 0xA11CE;
        address signer = vm.addr(pk);
        relay.setOperator(officer);

        bytes memory data = abi.encodeWithSelector(SigilTarget.setValue.selector, 7);
        uint256 deadline = block.timestamp + 1000;

        bytes memory sig0 = _sign(pk, _digest(relay, signer, address(target), data, 0, deadline));
        vm.prank(officer);
        (bool ok0, ) = relay.execute(signer, address(target), data, 0, deadline, sig0);
        require(ok0);
        require(relay.nonces(signer) == 1);

        bytes memory sig1 = _sign(pk, _digest(relay, signer, address(target), data, 1, deadline));
        vm.prank(officer);
        (bool ok1, ) = relay.execute(signer, address(target), data, 1, deadline, sig1);
        require(ok1);
        require(relay.nonces(signer) == 2);
        require(target.value() == 7);
    }

    function testWrongNonceReverts() external {
        AuroraSigilRelay relay = new AuroraSigilRelay();
        SigilTarget target = new SigilTarget();
        address officer = address(0x0F1CE);
        uint256 pk = 0xA11CE;
        address signer = vm.addr(pk);
        relay.setOperator(officer);

        bytes memory data = abi.encodeWithSelector(SigilTarget.setValue.selector, 7);
        uint256 deadline = block.timestamp + 1000;
        bytes memory sig = _sign(pk, _digest(relay, signer, address(target), data, 5, deadline));

        vm.prank(officer);
        try relay.execute(signer, address(target), data, 5, deadline, sig) { revert("expected NonceMismatch"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NonceMismatch.selector)));
        }
    }

    function testExpiredDeadlineReverts() external {
        AuroraSigilRelay relay = new AuroraSigilRelay();
        SigilTarget target = new SigilTarget();
        address officer = address(0x0F1CE);
        uint256 pk = 0xA11CE;
        address signer = vm.addr(pk);
        relay.setOperator(officer);

        bytes memory data = abi.encodeWithSelector(SigilTarget.setValue.selector, 7);
        uint256 deadline = block.timestamp - 1;
        bytes memory sig = _sign(pk, _digest(relay, signer, address(target), data, 0, deadline));

        vm.prank(officer);
        try relay.execute(signer, address(target), data, 0, deadline, sig) { revert("expected Expired"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Expired.selector)));
        }
    }

    function testInvalidSignatureReverts() external {
        AuroraSigilRelay relay = new AuroraSigilRelay();
        SigilTarget target = new SigilTarget();
        address officer = address(0x0F1CE);
        uint256 pk = 0xA11CE;
        uint256 wrongPk = 0xB0B;
        address signer = vm.addr(pk);
        relay.setOperator(officer);

        bytes memory data = abi.encodeWithSelector(SigilTarget.setValue.selector, 7);
        uint256 deadline = block.timestamp + 1000;
        bytes memory sig = _sign(wrongPk, _digest(relay, signer, address(target), data, 0, deadline));

        vm.prank(officer);
        try relay.execute(signer, address(target), data, 0, deadline, sig) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
        require(relay.nonces(signer) == 0);
    }

    function testZeroTargetReverts() external {
        AuroraSigilRelay relay = new AuroraSigilRelay();
        address officer = address(0x0F1CE);
        uint256 pk = 0xA11CE;
        address signer = vm.addr(pk);
        relay.setOperator(officer);

        bytes memory data = abi.encodeWithSelector(SigilTarget.setValue.selector, 7);
        uint256 deadline = block.timestamp + 1000;
        bytes memory sig = _sign(pk, _digest(relay, signer, address(0), data, 0, deadline));

        vm.prank(officer);
        try relay.execute(signer, address(0), data, 0, deadline, sig) { revert("expected ZeroTarget"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroTarget.selector)));
        }
    }
}
