// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ThistleVoucherDesk} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 timestamp) external;
}

contract TestVoucherToken {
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

contract ThistleVoucherFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant KEY = 0x123456;
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    event OperatorSet(address indexed account);
    event SignerSet(address indexed account);
    event Claimed(address indexed account, uint256 indexed nonce, uint256 amount);

    function setup() private returns (ThistleVoucherDesk desk, TestVoucherToken asset) {
        asset = new TestVoucherToken();
        desk = new ThistleVoucherDesk(address(asset), vm.addr(KEY), 100);
        asset.mint(address(desk), 100);
    }

    function signature(ThistleVoucherDesk desk, address account, uint256 amount, uint256 nonce, uint256 deadline, uint256 key) private returns (uint8, bytes32, bytes32) {
        bytes32 payload = keccak256(abi.encode(block.chainid, address(desk), account, amount, nonce, deadline));
        return vm.sign(key, keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", payload)));
    }

    function testConstructorAndRoleEvents() external {
        (ThistleVoucherDesk desk, TestVoucherToken asset) = setup();
        require(desk.admin() == address(this) && desk.operator() == address(0));
        require(desk.signer() == vm.addr(KEY) && desk.token() == address(asset));
        require(desk.limit() == 100 && desk.distributed() == 0);
        vm.expectEmit(true, false, false, true, address(desk));
        emit OperatorSet(BOB);
        desk.setOperator(BOB);
        vm.expectEmit(true, false, false, true, address(desk));
        emit SignerSet(ALICE);
        vm.prank(BOB);
        desk.setSigner(ALICE);
        require(desk.signer() == ALICE && desk.operator() == BOB);
        desk.setOperator(address(0));
        require(desk.operator() == address(0));
    }

    function testClaimsByMultipleAccounts() external {
        (ThistleVoucherDesk desk, TestVoucherToken asset) = setup();
        uint256 deadline = block.timestamp + 100;
        (uint8 v, bytes32 r, bytes32 s) = signature(desk, ALICE, 40, 7, deadline, KEY);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Claimed(ALICE, 7, 40);
        vm.prank(ALICE);
        desk.claim(40, 7, deadline, v, r, s);
        (v, r, s) = signature(desk, BOB, 60, 7, deadline, KEY);
        vm.prank(BOB);
        desk.claim(60, 7, deadline, v, r, s);
        require(asset.balanceOf(ALICE) == 40 && asset.balanceOf(BOB) == 60);
        require(desk.distributed() == 100 && desk.used(ALICE, 7) && desk.used(BOB, 7));
    }

    function testUsedAndLimitErrors() external {
        (ThistleVoucherDesk desk,) = setup();
        uint256 deadline = block.timestamp + 100;
        (uint8 v, bytes32 r, bytes32 s) = signature(desk, ALICE, 80, 1, deadline, KEY);
        vm.prank(ALICE);
        desk.claim(80, 1, deadline, v, r, s);
        vm.expectRevert(IContract.Used.selector);
        vm.prank(ALICE);
        desk.claim(80, 1, deadline, v, r, s);
        vm.expectRevert(IContract.LimitExceeded.selector);
        vm.prank(BOB);
        desk.claim(21, 2, deadline, 27, bytes32(0), bytes32(0));
        require(desk.distributed() == 80);
    }

    function testInvalidAmountAndExpired() external {
        (ThistleVoucherDesk desk,) = setup();
        vm.expectRevert(IContract.InvalidAmount.selector);
        desk.claim(0, 1, 0, 27, bytes32(0), bytes32(0));
        vm.warp(1000);
        vm.expectRevert(IContract.Expired.selector);
        desk.claim(1, 1, 999, 27, bytes32(0), bytes32(0));
    }

    function testWrongSignerAndRecipient() external {
        (ThistleVoucherDesk desk,) = setup();
        uint256 deadline = block.timestamp + 100;
        (uint8 v, bytes32 r, bytes32 s) = signature(desk, ALICE, 10, 3, deadline, KEY);
        vm.expectRevert(IContract.InvalidSignature.selector);
        vm.prank(BOB);
        desk.claim(10, 3, deadline, v, r, s);
        (v, r, s) = signature(desk, ALICE, 10, 3, deadline, 0x9876);
        vm.expectRevert(IContract.InvalidSignature.selector);
        vm.prank(ALICE);
        desk.claim(10, 3, deadline, v, r, s);
        require(!desk.used(ALICE, 3));
    }

    function testTransferFailureRollsBack() external {
        (ThistleVoucherDesk desk, TestVoucherToken asset) = setup();
        asset.setFail(true);
        uint256 deadline = block.timestamp + 100;
        (uint8 v, bytes32 r, bytes32 s) = signature(desk, ALICE, 10, 4, deadline, KEY);
        vm.expectRevert(IContract.TransferFailed.selector);
        vm.prank(ALICE);
        desk.claim(10, 4, deadline, v, r, s);
        require(!desk.used(ALICE, 4) && desk.distributed() == 0);
        asset.setFail(false);
        vm.prank(ALICE);
        desk.claim(10, 4, deadline, v, r, s);
        require(asset.balanceOf(ALICE) == 10);
    }

    function testOperatorSignerValidationAndAdminGate() external {
        (ThistleVoucherDesk desk,) = setup();
        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(ALICE);
        desk.setOperator(ALICE);
        desk.setOperator(BOB);
        vm.expectRevert(IContract.InvalidAddress.selector);
        vm.prank(BOB);
        desk.setSigner(address(0));
        require(desk.signer() == vm.addr(KEY));
    }

    function testConstructorErrors() external {
        vm.expectRevert(IContract.InvalidAddress.selector);
        new ThistleVoucherDesk(address(0), ALICE, 1);
        vm.expectRevert(IContract.InvalidAddress.selector);
        new ThistleVoucherDesk(ALICE, address(0), 1);
        vm.expectRevert(IContract.InvalidAmount.selector);
        new ThistleVoucherDesk(ALICE, BOB, 0);
    }
}
