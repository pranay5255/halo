// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MyrtleAllocationDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    bool public fail;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { fail = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (fail) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MyrtleAllocationFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0xB0B);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xBEEF);
    event OperatorChanged(address indexed operator);
    event Distributed(uint256 indexed index, address indexed account, uint256 amount);

    function leaf(uint256 index, address account, uint256 amount) private pure returns (bytes32) {
        return keccak256(abi.encode(index, account, amount));
    }

    function pair(bytes32 a, bytes32 b) private pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    function setupOne(uint256 cap) private returns (MyrtleAllocationDesk desk, FunctionalToken coin) {
        coin = new FunctionalToken();
        desk = new MyrtleAllocationDesk(address(coin), address(this), OP, leaf(7, ALICE, 10), cap);
        coin.mint(address(desk), cap);
    }

    function testSingleClaimAndEvent() external {
        (MyrtleAllocationDesk desk, FunctionalToken coin) = setupOne(30);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Distributed(7, ALICE, 10);
        vm.prank(OP);
        desk.distribute(7, ALICE, 10, new bytes32[](0));
        require(coin.balanceOf(ALICE) == 10 && desk.distributed() == 10 && desk.claimed(7));
        require(desk.admin() == address(this) && desk.operator() == OP);
        require(desk.token() == address(coin) && desk.root() == leaf(7, ALICE, 10) && desk.allocation() == 30);
    }

    function testTwoRecipientsWithProofs() external {
        FunctionalToken coin = new FunctionalToken();
        bytes32 a = leaf(1, ALICE, 10);
        bytes32 b = leaf(2, BOB, 20);
        MyrtleAllocationDesk desk = new MyrtleAllocationDesk(address(coin), address(this), OP, pair(a, b), 30);
        coin.mint(address(desk), 30);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = b;
        vm.prank(OP);
        desk.distribute(1, ALICE, 10, proof);
        proof[0] = a;
        vm.prank(OP);
        desk.distribute(2, BOB, 20, proof);
        require(coin.balanceOf(ALICE) == 10 && coin.balanceOf(BOB) == 20);
        require(desk.distributed() == 30 && desk.claimed(1) && desk.claimed(2));
    }

    function testOperatorChangeAndAuthorization() external {
        (MyrtleAllocationDesk desk,) = setupOne(30);
        vm.expectEmit(true, false, false, true, address(desk));
        emit OperatorChanged(BOB);
        desk.setOperator(BOB);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OP);
        desk.distribute(7, ALICE, 10, new bytes32[](0));
        vm.prank(BOB);
        desk.distribute(7, ALICE, 10, new bytes32[](0));
        require(desk.claimed(7));
    }

    function testOnlyAdminChangesOperator() external {
        (MyrtleAllocationDesk desk,) = setupOne(30);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OP);
        desk.setOperator(BOB);
        vm.expectRevert(IContract.InvalidSetup.selector);
        desk.setOperator(address(0));
        require(desk.operator() == OP);
    }

    function testRepeatedClaimReverts() external {
        (MyrtleAllocationDesk desk,) = setupOne(30);
        vm.prank(OP);
        desk.distribute(7, ALICE, 10, new bytes32[](0));
        vm.expectRevert(IContract.AlreadyClaimed.selector);
        vm.prank(OP);
        desk.distribute(7, ALICE, 10, new bytes32[](0));
        require(desk.distributed() == 10);
    }

    function testInvalidClaimAndProof() external {
        (MyrtleAllocationDesk desk,) = setupOne(30);
        vm.expectRevert(IContract.InvalidClaim.selector);
        vm.prank(OP);
        desk.distribute(7, address(0), 10, new bytes32[](0));
        vm.expectRevert(IContract.InvalidProof.selector);
        vm.prank(OP);
        desk.distribute(7, BOB, 10, new bytes32[](0));
        require(!desk.claimed(7) && desk.distributed() == 0);
    }

    function testAllocationLimit() external {
        (MyrtleAllocationDesk desk,) = setupOne(9);
        vm.expectRevert(IContract.AllocationExceeded.selector);
        vm.prank(OP);
        desk.distribute(7, ALICE, 10, new bytes32[](0));
        require(!desk.claimed(7) && desk.distributed() == 0);
    }

    function testTransferFailureRollsBack() external {
        (MyrtleAllocationDesk desk, FunctionalToken coin) = setupOne(30);
        coin.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        vm.prank(OP);
        desk.distribute(7, ALICE, 10, new bytes32[](0));
        require(!desk.claimed(7) && desk.distributed() == 0);
    }

    function testInvalidConstructor() external {
        vm.expectRevert(IContract.InvalidSetup.selector);
        new MyrtleAllocationDesk(address(0), address(this), OP, bytes32(uint256(1)), 1);
    }
}
