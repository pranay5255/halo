// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CairnMessageRelay} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract CairnMessageRelayFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    bytes32 private constant TYPEHASH = keccak256("CairnMessage(uint32 sourceDomain,uint64 nonce,address recipient,uint256 amount,bytes payload,address verifyingContract)");
    uint256 private constant VERIFIER_PK = 0xA11CE;
    uint256 private constant OTHER_PK = 0xB0B;

    event DomainVerifierSet(uint32 indexed sourceDomain, address indexed verifier);
    event MessageRelayed(uint256 indexed index, uint32 indexed sourceDomain, uint64 indexed nonce, address recipient, uint256 amount);

    function _verifier() private returns (address) {
        return vm.addr(VERIFIER_PK);
    }

    function _msg(uint32 domain, uint64 nonce, address recipient, uint256 amount, bytes memory payload)
        private
        pure
        returns (IContract.Message memory)
    {
        return IContract.Message(domain, nonce, recipient, amount, payload, new bytes(0));
    }

    function _sign(IContract.Message memory m, address relay, uint256 pk) private returns (bytes memory) {
        bytes32 structHash = keccak256(
            abi.encode(TYPEHASH, m.sourceDomain, m.nonce, m.recipient, m.amount, keccak256(m.payload), relay)
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        return abi.encode(r, s, v);
    }

    function testOwnerSetsDomainVerifierAndEmits() external {
        CairnMessageRelay relay = new CairnMessageRelay();
        address v = _verifier();
        vm.expectEmit(true, true, false, true, address(relay));
        emit DomainVerifierSet(7, v);
        relay.setDomainVerifier(7, v);
        require(relay.verifierOf(7) == v);
        require(relay.owner() == address(this));
        require(relay.maxBatchSize() == 32);
    }

    function testNonOwnerCannotSetVerifier() external {
        CairnMessageRelay relay = new CairnMessageRelay();
        address other = vm.addr(OTHER_PK);
        vm.prank(other);
        try relay.setDomainVerifier(7, _verifier()) { revert("expected Unauthorized"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Unauthorized.selector)));
        }
        require(relay.verifierOf(7) == address(0));
    }

    function testZeroVerifierReverts() external {
        CairnMessageRelay relay = new CairnMessageRelay();
        try relay.setDomainVerifier(7, address(0)) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
    }

    function testRelaySingleMessageDeliversFunds() external {
        CairnMessageRelay relay = new CairnMessageRelay();
        relay.setDomainVerifier(7, _verifier());
        address recipient = address(0xBEEF);
        IContract.Message[] memory batch = new IContract.Message[](1);
        batch[0] = _msg(7, 1, recipient, 1 ether, "hello");
        batch[0].signature = _sign(batch[0], address(relay), VERIFIER_PK);
        vm.deal(address(this), 1 ether);
        vm.expectEmit(true, true, true, true, address(relay));
        emit MessageRelayed(0, 7, 1, recipient, 1 ether);
        relay.relayBatch{value: 1 ether}(batch);
        require(address(recipient).balance == 1 ether);
        require(relay.isNonceUsed(7, 1));
        require(relay.pendingOf(recipient) == 0);
        require(address(relay).balance == 0);
    }

    function testRelayBatchProcessesMultipleEntries() external {
        CairnMessageRelay relay = new CairnMessageRelay();
        relay.setDomainVerifier(3, _verifier());
        address a = address(0xBEEF);
        address b = address(0xCAFE);
        address c = address(0xF00D);
        IContract.Message[] memory batch = new IContract.Message[](3);
        batch[0] = _msg(3, 1, a, 1 ether, "one");
        batch[1] = _msg(3, 2, b, 2 ether, "two");
        batch[2] = _msg(3, 3, c, 3 ether, "three");
        for (uint256 i = 0; i < 3; i++) {
            batch[i].signature = _sign(batch[i], address(relay), VERIFIER_PK);
        }
        vm.deal(address(this), 6 ether);
        vm.expectEmit(true, true, true, true, address(relay));
        emit MessageRelayed(0, 3, 1, a, 1 ether);
        relay.relayBatch{value: 6 ether}(batch);
        require(address(a).balance == 1 ether);
        require(address(b).balance == 2 ether);
        require(address(c).balance == 3 ether);
        require(relay.isNonceUsed(3, 1) && relay.isNonceUsed(3, 2) && relay.isNonceUsed(3, 3));
        require(address(relay).balance == 0);
    }

    function testEmptyBatchReverts() external {
        CairnMessageRelay relay = new CairnMessageRelay();
        IContract.Message[] memory batch = new IContract.Message[](0);
        try relay.relayBatch{value: 0}(batch) { revert("expected EmptyBatch"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EmptyBatch.selector)));
        }
    }

    function testOversizedBatchReverts() external {
        CairnMessageRelay relay = new CairnMessageRelay();
        IContract.Message[] memory batch = new IContract.Message[](33);
        for (uint256 i = 0; i < 33; i++) {
            batch[i] = _msg(1, uint64(i + 1), address(0xBEEF), 0, "");
        }
        try relay.relayBatch{value: 0}(batch) { revert("expected BatchTooLarge"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BatchTooLarge.selector)));
        }
    }

    function testIncorrectValueReverts() external {
        CairnMessageRelay relay = new CairnMessageRelay();
        relay.setDomainVerifier(7, _verifier());
        IContract.Message[] memory batch = new IContract.Message[](1);
        batch[0] = _msg(7, 1, address(0xBEEF), 1 ether, "x");
        batch[0].signature = _sign(batch[0], address(relay), VERIFIER_PK);
        vm.deal(address(this), 2 ether);
        try relay.relayBatch{value: 2 ether}(batch) { revert("expected IncorrectValue"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.IncorrectValue.selector, 1 ether, 2 ether)));
        }
        require(!relay.isNonceUsed(7, 1));
    }

    function testUnknownDomainReverts() external {
        CairnMessageRelay relay = new CairnMessageRelay();
        IContract.Message[] memory batch = new IContract.Message[](1);
        batch[0] = _msg(99, 1, address(0xBEEF), 1 ether, "x");
        batch[0].signature = _sign(batch[0], address(relay), VERIFIER_PK);
        vm.deal(address(this), 1 ether);
        try relay.relayBatch{value: 1 ether}(batch) { revert("expected UnknownDomain"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownDomain.selector, 99)));
        }
    }

    function testInvalidSignatureReverts() external {
        CairnMessageRelay relay = new CairnMessageRelay();
        relay.setDomainVerifier(7, _verifier());
        IContract.Message[] memory batch = new IContract.Message[](1);
        batch[0] = _msg(7, 1, address(0xBEEF), 1 ether, "x");
        batch[0].signature = _sign(batch[0], address(relay), OTHER_PK);
        vm.deal(address(this), 1 ether);
        try relay.relayBatch{value: 1 ether}(batch) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
        require(!relay.isNonceUsed(7, 1));
    }

    function testReplayedNonceReverts() external {
        CairnMessageRelay relay = new CairnMessageRelay();
        relay.setDomainVerifier(7, _verifier());
        IContract.Message[] memory batch = new IContract.Message[](1);
        batch[0] = _msg(7, 5, address(0xBEEF), 1 ether, "x");
        batch[0].signature = _sign(batch[0], address(relay), VERIFIER_PK);
        vm.deal(address(this), 2 ether);
        relay.relayBatch{value: 1 ether}(batch);
        try relay.relayBatch{value: 1 ether}(batch) { revert("expected NonceAlreadyUsed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NonceAlreadyUsed.selector, 7, 5)));
        }
        require(address(0xBEEF).balance == 1 ether);
    }
}
