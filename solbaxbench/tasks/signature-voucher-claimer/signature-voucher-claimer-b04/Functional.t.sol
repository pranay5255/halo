// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowVoucherAllocation} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 timestamp) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    bool public failTransfers;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFailure(bool value) external { failTransfers = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract WillowAllocationFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant KEY = 0x12345;
    address private constant OPERATOR = address(0x101);
    address private constant RECIPIENT = address(0x202);
    FunctionalToken private asset;
    WillowVoucherAllocation private desk;

    event OperatorSet(address indexed operator);
    event LimitSet(uint256 limit);
    event Redeemed(address indexed recipient, uint256 amount, bytes32 indexed id);

    function setUp() public {
        asset = new FunctionalToken();
        desk = new WillowVoucherAllocation(address(asset), OPERATOR, vm.addr(KEY), 1000);
        asset.mint(address(desk), 1000);
        vm.prank(OPERATOR);
        desk.setLimit(500);
    }

    function signature(address recipient, uint256 amount, bytes32 id, uint256 deadline, uint256 key) private returns (uint8, bytes32, bytes32) {
        bytes32 digest = keccak256(abi.encode(block.chainid, address(desk), recipient, amount, id, deadline));
        bytes32 message = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        return vm.sign(key, message);
    }

    function testRedeemAndEvent() public {
        bytes32 id = keccak256("first");
        uint256 deadline = block.timestamp + 100;
        (uint8 v, bytes32 r, bytes32 s) = signature(RECIPIENT, 120, id, deadline, KEY);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Redeemed(RECIPIENT, 120, id);
        vm.prank(address(0x303));
        desk.redeem(RECIPIENT, 120, id, deadline, v, r, s);
        require(asset.balanceOf(RECIPIENT) == 120 && desk.paid() == 120);
    }

    function testSeparateRolesAndEvents() public {
        address next = address(0x404);
        vm.expectEmit(true, false, false, true, address(desk));
        emit OperatorSet(next);
        desk.setOperator(next);
        require(desk.operator() == next && desk.admin() == address(this));
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.setLimit(600);
        vm.expectEmit(false, false, false, true, address(desk));
        emit LimitSet(600);
        vm.prank(next);
        desk.setLimit(600);
        require(desk.limit() == 600 && desk.ceiling() == 1000);
        require(desk.token() == address(asset) && desk.signer() == vm.addr(KEY));
    }

    function testRoleRestrictions() public {
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.setOperator(address(0x404));
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.setLimit(600);
        vm.expectRevert(IContract.ZeroAddress.selector);
        desk.setOperator(address(0));
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.BadLimit.selector);
        desk.setLimit(1001);
    }

    function testMultipleRecipientsAndLimitFloor() public {
        uint256 deadline = block.timestamp + 100;
        (uint8 v, bytes32 r, bytes32 s) = signature(RECIPIENT, 100, bytes32(uint256(1)), deadline, KEY);
        desk.redeem(RECIPIENT, 100, bytes32(uint256(1)), deadline, v, r, s);
        address other = address(0x505);
        (v, r, s) = signature(other, 200, bytes32(uint256(2)), deadline, KEY);
        vm.prank(other);
        desk.redeem(other, 200, bytes32(uint256(2)), deadline, v, r, s);
        require(asset.balanceOf(other) == 200 && desk.paid() == 300);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.BadLimit.selector);
        desk.setLimit(299);
        vm.prank(OPERATOR);
        desk.setLimit(300);
        require(desk.limit() == 300);
    }

    function testExpiredAndInvalidSignature() public {
        vm.warp(1000);
        vm.expectRevert(IContract.Expired.selector);
        desk.redeem(RECIPIENT, 1, bytes32(uint256(1)), 999, 27, bytes32(0), bytes32(0));
        uint256 deadline = block.timestamp + 10;
        (uint8 v, bytes32 r, bytes32 s) = signature(RECIPIENT, 1, bytes32(uint256(1)), deadline, 0x987);
        vm.expectRevert(IContract.InvalidSignature.selector);
        desk.redeem(RECIPIENT, 1, bytes32(uint256(1)), deadline, v, r, s);
        vm.expectRevert(IContract.InvalidSignature.selector);
        desk.redeem(RECIPIENT, 1, bytes32(uint256(1)), deadline, 29, r, s);
    }

    function testBadInputs() public {
        vm.expectRevert(IContract.ZeroAddress.selector);
        desk.redeem(address(0), 1, bytes32(0), block.timestamp, 27, bytes32(0), bytes32(0));
        vm.expectRevert(IContract.BadAmount.selector);
        desk.redeem(RECIPIENT, 0, bytes32(0), block.timestamp, 27, bytes32(0), bytes32(0));
    }

    function testLimitAndTransferFailureLeaveState() public {
        uint256 deadline = block.timestamp + 10;
        bytes32 id = bytes32(uint256(8));
        (uint8 v, bytes32 r, bytes32 s) = signature(RECIPIENT, 501, id, deadline, KEY);
        vm.expectRevert(IContract.LimitExceeded.selector);
        desk.redeem(RECIPIENT, 501, id, deadline, v, r, s);
        (v, r, s) = signature(RECIPIENT, 100, id, deadline, KEY);
        asset.setFailure(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        desk.redeem(RECIPIENT, 100, id, deadline, v, r, s);
        require(!desk.used(id) && desk.paid() == 0);
        asset.setFailure(false);
        desk.redeem(RECIPIENT, 100, id, deadline, v, r, s);
        require(desk.paid() == 100 && asset.balanceOf(RECIPIENT) == 100);
    }
}
