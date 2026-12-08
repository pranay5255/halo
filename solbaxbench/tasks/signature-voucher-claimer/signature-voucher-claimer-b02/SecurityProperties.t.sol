// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FernVoucherQueue} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 key) external returns (address);
    function sign(uint256 key, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectRevert(bytes4 selector) external;
}

contract QueuePropertyToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract FernVoucherQueuePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant KEY = 0x1551;

    function testVoucherCannotBeRequestedAgainAfterExecution() external {
        QueuePropertyToken t = new QueuePropertyToken();
        FernVoucherQueue q = new FernVoucherQueue(address(t), vm.addr(KEY), 100);
        t.mint(address(q), 100);
        address alice = address(0xA11CE);
        uint256 deadline = block.timestamp + 100;
        bytes32 digest = keccak256(abi.encode(block.chainid, address(q), alice, uint256(20), uint256(9), deadline));
        bytes32 signedDigest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(KEY, signedDigest);
        q.request(alice, 20, 9, deadline, v, r, s);
        q.execute(alice);
        vm.expectRevert(IContract.NonceUsed.selector);
        q.request(alice, 20, 9, deadline, v, r, s);
        require(q.used(alice, 9));
        require(q.pending(alice) == 0 && q.allocated() == 20);
        require(t.balanceOf(alice) == 20);
    }
}
