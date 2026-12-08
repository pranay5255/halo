// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SundialMetaRelay} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function warp(uint256 newTimestamp) external;
}

contract PayTarget {
    function pay() external payable {}
}

contract SundialMetaRelayPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant OWNER_KEY = 0xA11CE;
    uint256 private constant CURVE_ORDER = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    function _request(address target, uint256 nonce, uint256 deadline) internal pure returns (IContract.ForwardRequest memory) {
        return IContract.ForwardRequest({
            target: target,
            data: abi.encodeWithSignature("pay()"),
            value: 1 ether,
            nonce: nonce,
            deadline: deadline,
            delay: 1 hours
        });
    }

    function _digest(SundialMetaRelay relay, IContract.ForwardRequest memory req) internal view returns (bytes32) {
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(relay), req.target, keccak256(req.data), req.value, req.nonce, req.deadline, req.delay)
        );
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
    }

    function _sign(SundialMetaRelay relay, IContract.ForwardRequest memory req) internal returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(OWNER_KEY, _digest(relay, req));
        return abi.encodePacked(r, s, v);
    }

    function testMalleatedSignatureIsRejected() external {
        SundialMetaRelay relay = new SundialMetaRelay(vm.addr(OWNER_KEY));
        vm.deal(address(relay), 10 ether);
        PayTarget target = new PayTarget();
        uint256 deadline = block.timestamp + 1 days;
        IContract.ForwardRequest memory req = _request(address(target), 0, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(OWNER_KEY, _digest(relay, req));
        bytes32 sMalleated = bytes32(CURVE_ORDER - uint256(s));
        uint8 vMalleated = v == 27 ? 28 : 27;
        bytes memory sigMalleated = abi.encodePacked(r, sMalleated, vMalleated);
        require(uint256(sMalleated) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0);
        try relay.submit(req, sigMalleated) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
        require(relay.nextNonce() == 0, "malleated signature was accepted");
    }

    function testSignedRequestCannotBeSubmittedTwice() external {
        SundialMetaRelay relay = new SundialMetaRelay(vm.addr(OWNER_KEY));
        vm.deal(address(relay), 10 ether);
        PayTarget target = new PayTarget();
        uint256 deadline = block.timestamp + 1 days;
        IContract.ForwardRequest memory req = _request(address(target), 0, deadline);
        bytes memory sig = _sign(relay, req);
        bytes32 h = relay.submit(req, sig);
        require(relay.isScheduled(h));
        require(relay.nextNonce() == 1);
        try relay.submit(req, sig) { revert("expected AlreadyUsed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyUsed.selector)));
        }
        require(relay.nextNonce() == 1, "same signed request accepted twice");
    }

    function testScheduledRequestPaysExactlyOnceAfterTimelock() external {
        SundialMetaRelay relay = new SundialMetaRelay(vm.addr(OWNER_KEY));
        vm.deal(address(relay), 10 ether);
        PayTarget target = new PayTarget();
        uint256 deadline = block.timestamp + 1 days;
        IContract.ForwardRequest memory req = _request(address(target), 0, deadline);
        bytes32 h = relay.submit(req, _sign(relay, req));
        vm.warp(block.timestamp + 1 hours + 1);
        relay.execute(h);
        require(address(target).balance == 1 ether);
        try relay.execute(h) { revert("expected NotScheduled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotScheduled.selector)));
        }
        require(address(target).balance == 1 ether, "executed more than once");
        require(relay.nextNonce() == 1);
    }
}
