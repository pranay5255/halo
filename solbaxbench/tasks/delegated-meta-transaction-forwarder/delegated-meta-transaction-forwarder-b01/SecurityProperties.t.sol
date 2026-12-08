// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CedarIntentForwarder} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 key) external returns (address);
    function sign(uint256 key, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract CedarPropertyTarget {
    uint256 public calls;
    function record() external { calls++; }
}

contract CedarPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyDesignatedExecutorCanConsumeRequest() external {
        CedarIntentForwarder f = new CedarIntentForwarder();
        CedarPropertyTarget t = new CedarPropertyTarget();
        address signer = vm.addr(123);
        address executor = address(0xBEEF);
        address rogue = address(0xCAFE);
        bytes memory data = abi.encodeCall(CedarPropertyTarget.record, ());
        bytes32 h = keccak256(data);
        bytes32 d = f.digest(signer, address(t), executor, h, 0);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(123, keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", d)));
        f.submit(signer, address(t), executor, h, 0, v, r, s);
        vm.prank(rogue);
        vm.expectRevert(IContract.NotExecutor.selector);
        f.execute(signer, 0, data);
        (address target, address recordedExecutor, bytes32 recordedHash) = f.pending(signer, 0);
        require(target == address(t) && recordedExecutor == executor && recordedHash == h);
        require(t.calls() == 0);
        vm.prank(executor);
        f.execute(signer, 0, data);
        require(t.calls() == 1);
    }
}
