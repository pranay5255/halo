// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HarborQuorumWallet} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract HarborQuorumFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant SIGNER_A = address(0xA11);
    address private constant SIGNER_B = address(0xB22);
    address private constant OPERATOR = address(0xC33);
    address private constant PAYEE = address(0xD44);

    event OperatorSet(address indexed account);
    event Funded(address indexed sender, uint256 amount);
    event Proposed(uint256 indexed id, address indexed to, uint256 amount);
    event Approved(uint256 indexed id, address indexed signer, uint256 count);
    event Executed(uint256 indexed id);

    function makeWallet() private returns (HarborQuorumWallet wallet) {
        address[] memory signers = new address[](2);
        signers[0] = SIGNER_A;
        signers[1] = SIGNER_B;
        wallet = new HarborQuorumWallet(signers, 2);
        wallet.setOperator(OPERATOR);
    }

    function testConfigurationAndOperatorEvent() external {
        HarborQuorumWallet wallet = makeWallet();
        require(wallet.admin() == address(this));
        require(wallet.operator() == OPERATOR);
        require(wallet.threshold() == 2);
        require(wallet.isSigner(SIGNER_A) && wallet.isSigner(SIGNER_B));
        require(!wallet.isSigner(OPERATOR));
        vm.expectEmit(true, false, false, true, address(wallet));
        emit OperatorSet(address(0));
        wallet.setOperator(address(0));
        require(wallet.operator() == address(0));
    }

    function testFundAndProposeEvents() external {
        HarborQuorumWallet wallet = makeWallet();
        vm.deal(address(this), 3 ether);
        vm.expectEmit(true, false, false, true, address(wallet));
        emit Funded(address(this), 3 ether);
        wallet.fund{value: 3 ether}();
        vm.expectEmit(true, true, false, true, address(wallet));
        emit Proposed(0, PAYEE, 1 ether);
        vm.prank(OPERATOR);
        require(wallet.propose(payable(PAYEE), 1 ether) == 0);
        require(wallet.proposalCount() == 1);
        (address to, uint256 amount, uint256 count, bool executed) = wallet.proposal(0);
        require(to == PAYEE && amount == 1 ether && count == 0 && !executed);
    }

    function testApprovalsAndExecution() external {
        HarborQuorumWallet wallet = makeWallet();
        vm.deal(address(this), 2 ether);
        wallet.fund{value: 2 ether}();
        vm.prank(OPERATOR);
        wallet.propose(payable(PAYEE), 1 ether);
        vm.expectEmit(true, true, false, true, address(wallet));
        emit Approved(0, SIGNER_A, 1);
        vm.prank(SIGNER_A);
        wallet.approve(0);
        vm.prank(SIGNER_B);
        wallet.approve(0);
        require(wallet.hasApproved(0, SIGNER_A) && wallet.hasApproved(0, SIGNER_B));
        vm.expectEmit(true, false, false, false, address(wallet));
        emit Executed(0);
        vm.prank(OPERATOR);
        wallet.execute(0);
        require(PAYEE.balance == 1 ether && address(wallet).balance == 1 ether);
        (, , uint256 count, bool executed) = wallet.proposal(0);
        require(count == 2 && executed);
    }

    function testThresholdAndDuplicateApproval() external {
        HarborQuorumWallet wallet = makeWallet();
        vm.prank(OPERATOR);
        wallet.propose(payable(PAYEE), 1);
        vm.prank(SIGNER_A);
        wallet.approve(0);
        vm.expectRevert(IContract.AlreadyApproved.selector);
        vm.prank(SIGNER_A);
        wallet.approve(0);
        vm.expectRevert(IContract.InsufficientApprovals.selector);
        vm.prank(OPERATOR);
        wallet.execute(0);
    }

    function testRoleAndProposalErrors() external {
        HarborQuorumWallet wallet = makeWallet();
        vm.expectRevert(IContract.NotOperator.selector);
        wallet.propose(payable(PAYEE), 1);
        vm.expectRevert(IContract.NotSigner.selector);
        wallet.approve(0);
        vm.expectRevert(IContract.InvalidProposal.selector);
        vm.prank(OPERATOR);
        wallet.propose(payable(address(0)), 1);
        vm.expectRevert(IContract.InvalidProposal.selector);
        vm.prank(OPERATOR);
        wallet.propose(payable(PAYEE), 0);
        vm.expectRevert(IContract.UnknownProposal.selector);
        vm.prank(SIGNER_A);
        wallet.approve(0);
        vm.expectRevert(IContract.UnknownProposal.selector);
        wallet.proposal(0);
        vm.expectRevert(IContract.UnknownProposal.selector);
        wallet.hasApproved(0, SIGNER_A);
    }

    function testTransferFailureLeavesProposalPending() external {
        HarborQuorumWallet wallet = makeWallet();
        vm.prank(OPERATOR);
        wallet.propose(payable(PAYEE), 1 ether);
        vm.prank(SIGNER_A);
        wallet.approve(0);
        vm.prank(SIGNER_B);
        wallet.approve(0);
        vm.expectRevert(IContract.TransferFailed.selector);
        vm.prank(OPERATOR);
        wallet.execute(0);
        (, , uint256 count, bool executed) = wallet.proposal(0);
        require(count == 2 && !executed);
    }

    function testExecutedCannotBeReused() external {
        HarborQuorumWallet wallet = makeWallet();
        vm.deal(address(this), 1 ether);
        wallet.fund{value: 1 ether}();
        vm.prank(OPERATOR);
        wallet.propose(payable(PAYEE), 1 ether);
        vm.prank(SIGNER_A);
        wallet.approve(0);
        vm.prank(SIGNER_B);
        wallet.approve(0);
        vm.prank(OPERATOR);
        wallet.execute(0);
        vm.expectRevert(IContract.AlreadyExecuted.selector);
        vm.prank(OPERATOR);
        wallet.execute(0);
        vm.expectRevert(IContract.AlreadyExecuted.selector);
        vm.prank(SIGNER_A);
        wallet.approve(0);
    }

    function testOperatorChangePreservesApprovals() external {
        HarborQuorumWallet wallet = makeWallet();
        vm.prank(OPERATOR);
        wallet.propose(payable(PAYEE), 1);
        vm.prank(SIGNER_A);
        wallet.approve(0);
        address next = address(0xE55);
        wallet.setOperator(next);
        require(wallet.hasApproved(0, SIGNER_A));
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(OPERATOR);
        wallet.execute(0);
        vm.expectRevert(IContract.InsufficientApprovals.selector);
        vm.prank(next);
        wallet.execute(0);
    }

    function testInvalidConstruction() external {
        address[] memory signers = new address[](2);
        signers[0] = SIGNER_A;
        signers[1] = SIGNER_A;
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new HarborQuorumWallet(signers, 2);
        signers[1] = SIGNER_B;
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new HarborQuorumWallet(signers, 0);
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new HarborQuorumWallet(signers, 3);
    }
}
