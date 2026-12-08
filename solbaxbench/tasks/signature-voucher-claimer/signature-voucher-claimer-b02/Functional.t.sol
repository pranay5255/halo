// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FernVoucherQueue} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 key) external returns (address);
    function sign(uint256 key, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 timestamp) external;
}

contract QueueTestToken {
    mapping(address => uint256) public balanceOf;
    bool public fail;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { fail = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (fail) return false;
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract FernVoucherQueueFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant KEY = 0x1551;
    event Requested(address indexed account, uint256 amount, uint256 indexed nonce);
    event Executed(address indexed account, uint256 amount);

    function _setup(uint256 limit) private returns (FernVoucherQueue q, QueueTestToken t) {
        t = new QueueTestToken();
        q = new FernVoucherQueue(address(t), vm.addr(KEY), limit);
        t.mint(address(q), limit);
    }

    function _sig(FernVoucherQueue q, address account, uint256 amount, uint256 nonce, uint256 deadline, uint256 key) private returns (uint8, bytes32, bytes32) {
        bytes32 digest = keccak256(abi.encode(block.chainid, address(q), account, amount, nonce, deadline));
        return vm.sign(key, keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest)));
    }

    function _request(FernVoucherQueue q, address account, uint256 amount, uint256 nonce, uint256 deadline) private {
        (uint8 v, bytes32 r, bytes32 s) = _sig(q, account, amount, nonce, deadline, KEY);
        q.request(account, amount, nonce, deadline, v, r, s);
    }

    function testRequestAndExecuteEvents() external {
        (FernVoucherQueue q, QueueTestToken t) = _setup(100);
        address alice = address(0xA11CE);
        uint256 deadline = block.timestamp + 100;
        (uint8 v, bytes32 r, bytes32 s) = _sig(q, alice, 25, 7, deadline, KEY);
        vm.expectEmit(true, true, false, true, address(q));
        emit Requested(alice, 25, 7);
        q.request(alice, 25, 7, deadline, v, r, s);
        require(q.pending(alice) == 25 && q.allocated() == 25);
        vm.expectEmit(true, false, false, true, address(q));
        emit Executed(alice, 25);
        q.execute(alice);
        require(q.pending(alice) == 0 && t.balanceOf(alice) == 25);
        require(q.allocated() == 25);
    }

    function testMultipleAccountsAndRelayers() external {
        (FernVoucherQueue q, QueueTestToken t) = _setup(100);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        uint256 deadline = block.timestamp + 100;
        (uint8 v, bytes32 r, bytes32 s) = _sig(q, alice, 30, 1, deadline, KEY);
        vm.prank(address(0x1234));
        q.request(alice, 30, 1, deadline, v, r, s);
        _request(q, bob, 70, 1, deadline);
        vm.prank(address(0x5678));
        q.execute(bob);
        q.execute(alice);
        require(t.balanceOf(alice) == 30 && t.balanceOf(bob) == 70);
        require(q.allocated() == 100);
    }

    function testConfigurationAndEmptyState() external {
        (FernVoucherQueue q, QueueTestToken t) = _setup(42);
        require(q.token() == address(t) && q.issuer() == vm.addr(KEY));
        require(q.cap() == 42 && q.allocated() == 0);
        require(q.pending(address(0xABC)) == 0 && !q.used(address(0xABC), 4));
    }

    function testPendingAndMissingReverts() external {
        (FernVoucherQueue q,) = _setup(100);
        address alice = address(0xA11CE);
        uint256 deadline = block.timestamp + 100;
        vm.expectRevert(IContract.NoPending.selector);
        q.execute(alice);
        _request(q, alice, 10, 1, deadline);
        (uint8 v, bytes32 r, bytes32 s) = _sig(q, alice, 10, 2, deadline, KEY);
        vm.expectRevert(IContract.PendingExists.selector);
        q.request(alice, 10, 2, deadline, v, r, s);
    }

    function testInvalidInputsAndExpired() external {
        (FernVoucherQueue q,) = _setup(100);
        vm.expectRevert(IContract.InvalidAddress.selector);
        q.request(address(0), 1, 0, block.timestamp, 27, bytes32(0), bytes32(0));
        vm.expectRevert(IContract.InvalidAmount.selector);
        q.request(address(0xA), 0, 0, block.timestamp, 27, bytes32(0), bytes32(0));
        vm.warp(100);
        vm.expectRevert(IContract.Expired.selector);
        q.request(address(0xA), 1, 0, 99, 27, bytes32(0), bytes32(0));
    }

    function testInvalidSignatureAndCap() external {
        (FernVoucherQueue q,) = _setup(10);
        address alice = address(0xA11CE);
        uint256 deadline = block.timestamp + 100;
        (uint8 v, bytes32 r, bytes32 s) = _sig(q, alice, 5, 0, deadline, 0x999);
        vm.expectRevert(IContract.InvalidSignature.selector);
        q.request(alice, 5, 0, deadline, v, r, s);
        vm.expectRevert(IContract.CapExceeded.selector);
        q.request(alice, 11, 0, deadline, v, r, s);
        require(q.allocated() == 0);
    }

    function testTransferFailureKeepsPending() external {
        (FernVoucherQueue q, QueueTestToken t) = _setup(100);
        address alice = address(0xA11CE);
        _request(q, alice, 20, 3, block.timestamp + 100);
        t.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        q.execute(alice);
        require(q.pending(alice) == 20 && q.allocated() == 20);
        t.setFail(false);
        q.execute(alice);
        require(t.balanceOf(alice) == 20);
    }

    function testDeadlineOnlyCheckedAtRequest() external {
        (FernVoucherQueue q, QueueTestToken t) = _setup(10);
        address alice = address(0xA11CE);
        uint256 deadline = block.timestamp + 1;
        _request(q, alice, 10, 0, deadline);
        vm.warp(deadline + 1);
        q.execute(alice);
        require(t.balanceOf(alice) == 10);
    }

    function testConstructorRejectsZeroAddress() external {
        vm.expectRevert(IContract.InvalidAddress.selector);
        new FernVoucherQueue(address(0), address(1), 10);
        vm.expectRevert(IContract.InvalidAddress.selector);
        new FernVoucherQueue(address(1), address(0), 10);
    }
}
