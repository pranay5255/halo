// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SageMeridianDistributor} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract DistributionToken {
    mapping(address => uint256) public balanceOf;
    bool public rejectTransfers;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setReject(bool value) external { rejectTransfers = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (rejectTransfers) return false;
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract SageMeridianFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event OperatorSet(address indexed account);
    event PauseSet(bool value);
    event Claimed(uint256 indexed index, address indexed account, uint256 amount);

    function leaf(uint256 index, address account, uint256 amount) private pure returns (bytes32) {
        return keccak256(abi.encode(index, account, amount));
    }

    function pair(bytes32 a, bytes32 b) private pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }

    function testInitializationAndOperatorEvent() external {
        DistributionToken t = new DistributionToken();
        bytes32 r = leaf(0, address(0x1234), 10);
        SageMeridianDistributor d = new SageMeridianDistributor(address(t), r, 100);
        require(d.admin() == address(this) && d.operator() == address(0));
        require(d.token() == address(t) && d.root() == r && d.limit() == 100);
        require(d.distributed() == 0 && !d.paused() && !d.claimed(0));
        vm.expectEmit(true, false, false, true, address(d));
        emit OperatorSet(address(0xBEEF));
        d.setOperator(address(0xBEEF));
        require(d.operator() == address(0xBEEF));
    }

    function testTwoClaimsWithProofsAndRelayers() external {
        DistributionToken t = new DistributionToken();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        bytes32 a = leaf(3, alice, 40);
        bytes32 b = leaf(9, bob, 60);
        SageMeridianDistributor d = new SageMeridianDistributor(address(t), pair(a, b), 100);
        t.mint(address(d), 100);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = b;
        vm.expectEmit(true, true, false, true, address(d));
        emit Claimed(3, alice, 40);
        vm.prank(address(0xCAFE));
        d.claim(3, alice, 40, proof);
        proof[0] = a;
        vm.prank(bob);
        d.claim(9, bob, 60, proof);
        require(t.balanceOf(alice) == 40 && t.balanceOf(bob) == 60);
        require(d.claimed(3) && d.claimed(9) && d.distributed() == 100);
    }

    function testOperatorPauseAndResume() external {
        DistributionToken t = new DistributionToken();
        address recipient = address(0x1234);
        address officer = address(0xABCD);
        SageMeridianDistributor d = new SageMeridianDistributor(address(t), leaf(1, recipient, 5), 5);
        t.mint(address(d), 5);
        d.setOperator(officer);
        vm.expectEmit(false, false, false, true, address(d));
        emit PauseSet(true);
        vm.prank(officer);
        d.setPaused(true);
        require(d.paused());
        bytes32[] memory proof = new bytes32[](0);
        vm.expectRevert(IContract.Paused.selector);
        d.claim(1, recipient, 5, proof);
        vm.prank(officer);
        d.setPaused(false);
        d.claim(1, recipient, 5, proof);
        require(t.balanceOf(recipient) == 5 && !d.paused());
    }

    function testRoleRotationAndAdminGate() external {
        DistributionToken t = new DistributionToken();
        SageMeridianDistributor d = new SageMeridianDistributor(address(t), bytes32(uint256(1)), 1);
        address oldOfficer = address(0x1111);
        address newOfficer = address(0x2222);
        d.setOperator(oldOfficer);
        d.setOperator(newOfficer);
        vm.prank(oldOfficer);
        vm.expectRevert(IContract.NotAdmin.selector);
        d.setOperator(oldOfficer);
        vm.expectRevert(IContract.ZeroAddress.selector);
        d.setOperator(address(0));
        vm.prank(newOfficer);
        d.setPaused(true);
        require(d.paused() && d.operator() == newOfficer);
    }

    function testInvalidProofAndDuplicate() external {
        DistributionToken t = new DistributionToken();
        address recipient = address(0x1234);
        SageMeridianDistributor d = new SageMeridianDistributor(address(t), leaf(7, recipient, 8), 8);
        t.mint(address(d), 8);
        bytes32[] memory proof = new bytes32[](0);
        vm.expectRevert(IContract.InvalidProof.selector);
        d.claim(7, recipient, 7, proof);
        d.claim(7, recipient, 8, proof);
        vm.expectRevert(IContract.AlreadyClaimed.selector);
        d.claim(7, recipient, 8, proof);
        require(d.distributed() == 8);
    }

    function testAllocationLimit() external {
        DistributionToken t = new DistributionToken();
        address recipient = address(0x1234);
        SageMeridianDistributor d = new SageMeridianDistributor(address(t), leaf(2, recipient, 11), 10);
        t.mint(address(d), 11);
        bytes32[] memory proof = new bytes32[](0);
        vm.expectRevert(IContract.LimitExceeded.selector);
        d.claim(2, recipient, 11, proof);
        require(!d.claimed(2) && d.distributed() == 0);
    }

    function testTransferFailureRestoresClaim() external {
        DistributionToken t = new DistributionToken();
        address recipient = address(0x1234);
        SageMeridianDistributor d = new SageMeridianDistributor(address(t), leaf(2, recipient, 11), 11);
        t.mint(address(d), 11);
        t.setReject(true);
        bytes32[] memory proof = new bytes32[](0);
        vm.expectRevert(IContract.TransferFailed.selector);
        d.claim(2, recipient, 11, proof);
        require(!d.claimed(2) && d.distributed() == 0);
        t.setReject(false);
        d.claim(2, recipient, 11, proof);
        require(t.balanceOf(recipient) == 11);
    }

    function testArgumentAndConstructorErrors() external {
        vm.expectRevert(IContract.ZeroAddress.selector);
        new SageMeridianDistributor(address(0), bytes32(uint256(1)), 1);
        DistributionToken t = new DistributionToken();
        vm.expectRevert(IContract.InvalidAllocation.selector);
        new SageMeridianDistributor(address(t), bytes32(0), 1);
        vm.expectRevert(IContract.InvalidAllocation.selector);
        new SageMeridianDistributor(address(t), bytes32(uint256(1)), 0);
        SageMeridianDistributor d = new SageMeridianDistributor(address(t), bytes32(uint256(1)), 1);
        bytes32[] memory proof = new bytes32[](0);
        vm.expectRevert(IContract.ZeroAddress.selector);
        d.claim(0, address(0), 1, proof);
        vm.expectRevert(IContract.InvalidAllocation.selector);
        d.claim(0, address(0x1234), 0, proof);
    }
}
