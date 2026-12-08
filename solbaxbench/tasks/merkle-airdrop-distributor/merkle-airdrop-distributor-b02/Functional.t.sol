// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MyrtleProofDistributor} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract DistributionToken {
    mapping(address => uint256) public balanceOf;
    bool public failTransfers;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { failTransfers = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MyrtleProofDistributorFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    event Requested(uint256 indexed index, address indexed account, uint256 amount);
    event Executed(uint256 indexed index, address indexed account, uint256 amount);

    function leaf(uint256 index, address account, uint256 amount) private pure returns (bytes32) {
        return keccak256(abi.encode(index, account, amount));
    }

    function pair(bytes32 a, bytes32 b) private pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    function single(uint256 limit) private returns (DistributionToken t, MyrtleProofDistributor d) {
        t = new DistributionToken();
        d = new MyrtleProofDistributor(address(t), leaf(7, ALICE, 50), limit);
    }

    function testRequestAndExecutionEmitAndPay() external {
        (DistributionToken t, MyrtleProofDistributor d) = single(100);
        t.mint(address(d), 50);
        bytes32[] memory proof = new bytes32[](0);
        vm.expectEmit(true, true, false, true, address(d));
        emit Requested(7, ALICE, 50);
        vm.prank(ALICE);
        d.request(7, 50, proof);
        (address account, uint128 amount, bool requested, bool executed) = d.requestInfo(7);
        require(account == ALICE && amount == 50 && requested && !executed);
        require(d.requestedTotal() == 50);
        vm.expectEmit(true, true, false, true, address(d));
        emit Executed(7, ALICE, 50);
        vm.prank(BOB);
        d.execute(7);
        require(t.balanceOf(ALICE) == 50 && t.balanceOf(address(d)) == 0);
        (account, amount, requested, executed) = d.requestInfo(7);
        require(account == ALICE && amount == 50 && requested && executed);
        require(d.requestedTotal() == 50);
    }

    function testTwoActorsWithProofs() external {
        DistributionToken t = new DistributionToken();
        bytes32 a = leaf(1, ALICE, 30);
        bytes32 b = leaf(2, BOB, 70);
        MyrtleProofDistributor d = new MyrtleProofDistributor(address(t), pair(a, b), 100);
        t.mint(address(d), 100);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = b;
        vm.prank(ALICE);
        d.request(1, 30, proof);
        proof[0] = a;
        vm.prank(BOB);
        d.request(2, 70, proof);
        d.execute(2);
        d.execute(1);
        require(t.balanceOf(ALICE) == 30 && t.balanceOf(BOB) == 70);
        require(d.requestedTotal() == 100);
    }

    function testInvalidProofAndAmount() external {
        (, MyrtleProofDistributor d) = single(100);
        bytes32[] memory proof = new bytes32[](0);
        vm.expectRevert(IContract.InvalidAmount.selector);
        vm.prank(ALICE);
        d.request(7, 0, proof);
        vm.expectRevert(IContract.InvalidProof.selector);
        vm.prank(BOB);
        d.request(7, 50, proof);
        require(d.requestedTotal() == 0);
    }

    function testRepeatedRequestAndExecution() external {
        (DistributionToken t, MyrtleProofDistributor d) = single(100);
        t.mint(address(d), 50);
        bytes32[] memory proof = new bytes32[](0);
        vm.prank(ALICE);
        d.request(7, 50, proof);
        vm.expectRevert(IContract.AlreadyRequested.selector);
        vm.prank(ALICE);
        d.request(7, 50, proof);
        d.execute(7);
        vm.expectRevert(IContract.NotPending.selector);
        d.execute(7);
        vm.expectRevert(IContract.AlreadyRequested.selector);
        vm.prank(ALICE);
        d.request(7, 50, proof);
    }

    function testAllocationLimit() external {
        (, MyrtleProofDistributor d) = single(49);
        bytes32[] memory proof = new bytes32[](0);
        vm.expectRevert(IContract.AllocationExceeded.selector);
        vm.prank(ALICE);
        d.request(7, 50, proof);
        require(d.requestedTotal() == 0);
    }

    function testTransferFailureLeavesPending() external {
        (DistributionToken t, MyrtleProofDistributor d) = single(50);
        t.mint(address(d), 50);
        bytes32[] memory proof = new bytes32[](0);
        vm.prank(ALICE);
        d.request(7, 50, proof);
        t.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        d.execute(7);
        (,, bool requested, bool executed) = d.requestInfo(7);
        require(requested && !executed && d.requestedTotal() == 50);
        t.setFail(false);
        d.execute(7);
        require(t.balanceOf(ALICE) == 50);
    }

    function testEmptyRecordAndConfiguration() external {
        (DistributionToken t, MyrtleProofDistributor d) = single(100);
        require(d.token() == address(t) && d.root() == leaf(7, ALICE, 50) && d.allocationLimit() == 100);
        (address account, uint128 amount, bool requested, bool executed) = d.requestInfo(99);
        require(account == address(0) && amount == 0 && !requested && !executed);
        vm.expectRevert(IContract.NotPending.selector);
        d.execute(99);
    }

    function testInvalidSetup() external {
        vm.expectRevert(IContract.InvalidSetup.selector);
        new MyrtleProofDistributor(address(0), bytes32(uint256(1)), 1);
        vm.expectRevert(IContract.InvalidSetup.selector);
        new MyrtleProofDistributor(address(123), bytes32(0), 1);
        vm.expectRevert(IContract.InvalidSetup.selector);
        new MyrtleProofDistributor(address(123), bytes32(uint256(1)), 0);
    }
}
