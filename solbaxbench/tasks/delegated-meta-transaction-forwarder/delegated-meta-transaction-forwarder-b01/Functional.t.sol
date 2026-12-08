// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CedarIntentForwarder} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 key) external returns (address);
    function sign(uint256 key, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract CedarTarget {
    uint256 public value;
    address public caller;
    function set(uint256 x) external returns (uint256) { value = x; caller = msg.sender; return x + 1; }
    function fail() external pure { revert(); }
}

contract CedarFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Requested(address indexed signer, uint256 indexed id, address indexed executor, address target, bytes32 dataHash);
    event Executed(address indexed signer, uint256 indexed id, address indexed executor);

    function _submit(CedarIntentForwarder f, uint256 key, address target, address executor, bytes memory data, uint256 id) private returns (address signer) {
        signer = vm.addr(key);
        bytes32 h = keccak256(data);
        bytes32 d = f.digest(signer, target, executor, h, id);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", d)));
        f.submit(signer, target, executor, h, id, v, r, s);
    }

    function testRequestAndExecuteEvents() external {
        CedarIntentForwarder f = new CedarIntentForwarder();
        CedarTarget t = new CedarTarget();
        address signer = vm.addr(11);
        address executor = address(0x1234);
        bytes memory data = abi.encodeCall(CedarTarget.set, (42));
        vm.expectEmit(true, true, true, true, address(f));
        emit Requested(signer, 0, executor, address(t), keccak256(data));
        _submit(f, 11, address(t), executor, data, 0);
        require(f.nonce(signer) == 1);
        {
            (address target, address officer, bytes32 recorded) = f.pending(signer, 0);
            require(target == address(t) && officer == executor && recorded == keccak256(data));
        }
        vm.expectEmit(true, true, true, true, address(f));
        emit Executed(signer, 0, executor);
        vm.prank(executor);
        bytes memory result = f.execute(signer, 0, data);
        require(abi.decode(result, (uint256)) == 43 && t.value() == 42 && t.caller() == address(f));
        (address targetAfter, address officerAfter, bytes32 recordedAfter) = f.pending(signer, 0);
        require(targetAfter == address(0) && officerAfter == address(0) && recordedAfter == bytes32(0));
    }

    function testMultipleSignersAndSequentialRequests() external {
        CedarIntentForwarder f = new CedarIntentForwarder();
        CedarTarget t = new CedarTarget();
        bytes memory a = abi.encodeCall(CedarTarget.set, (1));
        bytes memory b = abi.encodeCall(CedarTarget.set, (2));
        address one = _submit(f, 11, address(t), address(this), a, 0);
        address two = _submit(f, 12, address(t), address(this), b, 0);
        _submit(f, 11, address(t), address(this), b, 1);
        require(f.nonce(one) == 2 && f.nonce(two) == 1);
        f.execute(one, 1, b);
        f.execute(two, 0, b);
        f.execute(one, 0, a);
        require(t.value() == 1);
    }

    function testInvalidAddressAndNonce() external {
        CedarIntentForwarder f = new CedarIntentForwarder();
        vm.expectRevert(IContract.InvalidAddress.selector);
        f.submit(address(0), address(1), address(2), bytes32(0), 0, 27, bytes32(0), bytes32(0));
        vm.expectRevert(IContract.InvalidNonce.selector);
        f.submit(address(3), address(1), address(2), bytes32(0), 1, 27, bytes32(0), bytes32(0));
    }

    function testInvalidSignature() external {
        CedarIntentForwarder f = new CedarIntentForwarder();
        address signer = vm.addr(11);
        vm.expectRevert(IContract.InvalidSignature.selector);
        f.submit(signer, address(3), address(4), bytes32(0), 0, 27, bytes32(0), bytes32(0));
        require(f.nonce(signer) == 0);
    }

    function testMissingAndWrongData() external {
        CedarIntentForwarder f = new CedarIntentForwarder();
        CedarTarget t = new CedarTarget();
        address signer = vm.addr(11);
        vm.expectRevert(IContract.MissingRequest.selector);
        f.execute(signer, 0, "");
        bytes memory data = abi.encodeCall(CedarTarget.set, (5));
        _submit(f, 11, address(t), address(this), data, 0);
        vm.expectRevert(IContract.DataMismatch.selector);
        f.execute(signer, 0, "wrong");
        (address target,,) = f.pending(signer, 0);
        require(target == address(t));
    }

    function testCallFailurePreservesRequest() external {
        CedarIntentForwarder f = new CedarIntentForwarder();
        CedarTarget t = new CedarTarget();
        bytes memory data = abi.encodeCall(CedarTarget.fail, ());
        address signer = _submit(f, 11, address(t), address(this), data, 0);
        vm.expectRevert(IContract.CallFailed.selector);
        f.execute(signer, 0, data);
        (address target, address executor, bytes32 h) = f.pending(signer, 0);
        require(target == address(t) && executor == address(this) && h == keccak256(data));
    }

    function testUsedNonceAndCompletedRequest() external {
        CedarIntentForwarder f = new CedarIntentForwarder();
        bytes memory data = hex"1234";
        address signer = _submit(f, 11, address(0x123), address(this), data, 0);
        f.execute(signer, 0, data);
        vm.expectRevert(IContract.MissingRequest.selector);
        f.execute(signer, 0, data);
        vm.expectRevert(IContract.InvalidNonce.selector);
        f.submit(signer, address(0x123), address(this), keccak256(data), 0, 27, bytes32(0), bytes32(0));
    }
}
