// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PloverBitmapEscrow} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address msgSender) external;
    function startPrank(address msgSender) external;
    function stopPrank() external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 revertData) external;
}

contract TestToken {
    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowances;

    function mint(address account, uint256 amount) external {
        balances[account] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowances[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address recipient, uint256 amount) external returns (bool) {
        uint256 balance = balances[msg.sender];
        if (balance < amount) return false;
        balances[msg.sender] = balance - amount;
        balances[recipient] += amount;
        return true;
    }

    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool) {
        uint256 allowed = allowances[sender][msg.sender];
        uint256 balance = balances[sender];
        if (allowed < amount || balance < amount) return false;
        allowances[sender][msg.sender] = allowed - amount;
        balances[sender] = balance - amount;
        balances[recipient] += amount;
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

contract PloverBitmapEscrowFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant APPROVER_KEY = 0xA11CE;
    address private constant RECEIVER = address(0xCAFE);

    event Contributed(address indexed account, uint256 amount, uint256 newTotal);
    event Settled(address indexed approver, address indexed recipient, uint256 amount, uint256 nonce);
    event ApprovalCancelled(address indexed approver, uint256 nonce);

    struct Fixture {
        TestToken token;
        PloverBitmapEscrow escrow;
        address approver;
        address other;
        uint64 deadline;
    }

    uint8 private sigV;
    bytes32 private sigR;
    bytes32 private sigS;

    function _fixture() private returns (Fixture memory f) {
        f.token = new TestToken();
        f.escrow = new PloverBitmapEscrow(address(f.token));
        f.approver = vm.addr(APPROVER_KEY);
        f.other = address(0xBEEF);
        f.deadline = uint64(block.timestamp + 1 days);
    }

    function _contribute(Fixture memory f, address account, uint256 amount) private {
        f.token.mint(account, amount);
        vm.startPrank(account);
        f.token.approve(address(f.escrow), amount);
        f.escrow.contribute(amount);
        vm.stopPrank();
    }

    function _sign(Fixture memory f, address recipient, uint256 amount, uint256 nonce) private {
        bytes32 digest = f.escrow.approvalDigest(f.approver, recipient, amount, nonce, f.deadline);
        (sigV, sigR, sigS) = vm.sign(APPROVER_KEY, digest);
    }

    function _settle(Fixture memory f, address recipient, uint256 amount, uint256 nonce) private {
        f.escrow.settle(f.approver, recipient, amount, nonce, f.deadline, sigV, sigR, sigS);
    }

    function testDeploymentViewsAndDigest() external {
        Fixture memory f = _fixture();
        bytes32 digest = f.escrow.approvalDigest(f.approver, RECEIVER, 1 ether, 4, f.deadline);
        require(f.escrow.token() == address(f.token));
        require(f.escrow.accountCap() == 100 ether);
        require(f.escrow.contributed(f.approver) == 0);
        require(!f.escrow.isApprovalUsed(f.approver, 4));
        require(digest != bytes32(0));
    }

    function testContributionsAccumulateToCapAndEmit() external {
        Fixture memory f = _fixture();
        f.token.mint(f.approver, 100 ether);
        vm.startPrank(f.approver);
        f.token.approve(address(f.escrow), 100 ether);
        vm.expectEmit(true, false, false, true, address(f.escrow));
        emit Contributed(f.approver, 60 ether, 60 ether);
        f.escrow.contribute(60 ether);
        vm.expectEmit(true, false, false, true, address(f.escrow));
        emit Contributed(f.approver, 40 ether, 100 ether);
        f.escrow.contribute(40 ether);
        vm.stopPrank();
        require(f.escrow.contributed(f.approver) == 100 ether);
        require(f.token.balanceOf(address(f.escrow)) == 100 ether);
    }

    function testCapIsIndependentForEachAccount() external {
        Fixture memory f = _fixture();
        _contribute(f, f.approver, 100 ether);
        _contribute(f, f.other, 100 ether);
        vm.startPrank(f.approver);
        vm.expectRevert(IContract.CapExceeded.selector);
        f.escrow.contribute(1);
        vm.stopPrank();
        require(f.escrow.contributed(f.approver) == 100 ether);
        require(f.escrow.contributed(f.other) == 100 ether);
    }

    function testUnorderedSettlementAcrossNoncesAndActors() external {
        Fixture memory f = _fixture();
        _contribute(f, f.approver, 30 ether);
        _contribute(f, f.other, 7 ether);
        _sign(f, RECEIVER, 12 ether, 200);
        vm.expectEmit(true, true, false, true, address(f.escrow));
        emit Settled(f.approver, RECEIVER, 12 ether, 200);
        vm.prank(f.other);
        _settle(f, RECEIVER, 12 ether, 200);
        _sign(f, RECEIVER, 5 ether, 3);
        _settle(f, RECEIVER, 5 ether, 3);
        require(f.escrow.contributed(f.approver) == 13 ether);
        require(f.escrow.contributed(f.other) == 7 ether);
        require(f.token.balanceOf(RECEIVER) == 17 ether);
        require(f.escrow.isApprovalUsed(f.approver, 200));
        require(f.escrow.isApprovalUsed(f.approver, 3));
        require(!f.escrow.isApprovalUsed(f.approver, 4));
    }

    function testDeadlineBoundaryAndExpiry() external {
        Fixture memory f = _fixture();
        _contribute(f, f.approver, 8 ether);
        _sign(f, RECEIVER, 3 ether, 1);
        vm.warp(f.deadline);
        _settle(f, RECEIVER, 3 ether, 1);
        _sign(f, RECEIVER, 1 ether, 2);
        vm.warp(uint256(f.deadline) + 1);
        vm.expectRevert(IContract.Expired.selector);
        _settle(f, RECEIVER, 1 ether, 2);
        require(f.escrow.contributed(f.approver) == 5 ether);
        require(f.token.balanceOf(RECEIVER) == 3 ether);
        require(!f.escrow.isApprovalUsed(f.approver, 2));
    }

    function testCancellationEmitsAndConsumesNonce() external {
        Fixture memory f = _fixture();
        _contribute(f, f.approver, 10 ether);
        _sign(f, RECEIVER, 2 ether, 9);
        vm.expectEmit(true, false, false, true, address(f.escrow));
        emit ApprovalCancelled(f.approver, 9);
        vm.prank(f.approver);
        f.escrow.cancelApproval(9);
        require(f.escrow.isApprovalUsed(f.approver, 9));
        vm.expectRevert(IContract.ApprovalUsed.selector);
        _settle(f, RECEIVER, 2 ether, 9);
        vm.startPrank(f.approver);
        vm.expectRevert(IContract.ApprovalUsed.selector);
        f.escrow.cancelApproval(9);
        vm.stopPrank();
        require(f.escrow.contributed(f.approver) == 10 ether);
        require(f.token.balanceOf(RECEIVER) == 0);
    }

    function testInvalidSettlementArgumentsRevert() external {
        Fixture memory f = _fixture();
        vm.warp(10);
        vm.expectRevert(IContract.ZeroAmount.selector);
        f.escrow.settle(f.approver, RECEIVER, 0, 0, f.deadline, 27, bytes32(0), bytes32(0));
        vm.expectRevert(IContract.InvalidNonce.selector);
        f.escrow.settle(f.approver, RECEIVER, 1 ether, 256, f.deadline, 27, bytes32(0), bytes32(0));
        vm.expectRevert(IContract.ZeroRecipient.selector);
        f.escrow.settle(f.approver, address(0), 1 ether, 0, f.deadline, 27, bytes32(0), bytes32(0));
        vm.expectRevert(IContract.Expired.selector);
        f.escrow.settle(f.approver, RECEIVER, 1 ether, 0, 0, 27, bytes32(0), bytes32(0));
    }

    function testWrongSignatureAndInsufficientContributionRevert() external {
        Fixture memory f = _fixture();
        _sign(f, RECEIVER, 5 ether, 1);
        vm.expectRevert(IContract.InvalidSignature.selector);
        f.escrow.settle(f.approver, f.other, 5 ether, 1, f.deadline, sigV, sigR, sigS);
        vm.expectRevert(IContract.InsufficientContribution.selector);
        _settle(f, RECEIVER, 5 ether, 1);
        require(!f.escrow.isApprovalUsed(f.approver, 1));
    }

    function testContributionFailuresAndNonceBoundariesRevert() external {
        Fixture memory f = _fixture();
        vm.expectRevert(IContract.ZeroAmount.selector);
        f.escrow.contribute(0);
        vm.startPrank(f.approver);
        vm.expectRevert(IContract.TokenTransferFailed.selector);
        f.escrow.contribute(1 ether);
        vm.stopPrank();
        require(f.escrow.contributed(f.approver) == 0);
        vm.expectRevert(IContract.InvalidNonce.selector);
        f.escrow.isApprovalUsed(f.approver, 256);
        vm.startPrank(f.other);
        vm.expectRevert(IContract.InvalidNonce.selector);
        f.escrow.cancelApproval(256);
        vm.stopPrank();
    }

    function testZeroTokenConstructorReverts() external {
        vm.expectRevert(IContract.ZeroToken.selector);
        new PloverBitmapEscrow(address(0));
    }
}
