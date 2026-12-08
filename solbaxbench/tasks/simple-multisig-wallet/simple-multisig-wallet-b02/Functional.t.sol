// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OrioleConsensusWallet} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address sender) external;
    function deal(address account, uint256 balance) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract OrioleConsensusWalletFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    OrioleConsensusWallet private wallet;
    address private first;
    address private second;
    address payable private recipient = payable(address(0xBEEF));

    event Proposed(uint256 indexed id, address indexed proposer, address indexed recipient, uint256 amount);
    event Approved(uint256 indexed id, address indexed signer, uint256 count);
    event Executed(uint256 indexed id, address indexed recipient, uint256 amount);

    function setUp() public {
        first = vm.addr(11);
        second = vm.addr(22);
        address[] memory accounts = new address[](2);
        accounts[0] = first;
        accounts[1] = second;
        wallet = new OrioleConsensusWallet(accounts, 2);
        vm.deal(address(this), 10 ether);
        wallet.fund{value: 5 ether}();
    }

    function proposeOne() private returns (uint256) {
        vm.prank(first);
        return wallet.propose(recipient, 1 ether);
    }

    function signAndApprove(uint256 id, uint256 key) private {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, wallet.approvalDigest(id));
        wallet.approve(id, v, r, s);
    }

    function testConfigurationAndFunding() external view {
        require(wallet.signer(first) && wallet.signer(second));
        require(!wallet.signer(address(this)));
        require(wallet.threshold() == 2 && wallet.nextId() == 0);
        require(address(wallet).balance == 5 ether);
    }

    function testProposalRecordsAndEmits() external {
        vm.expectEmit(true, true, true, true, address(wallet));
        emit Proposed(0, first, recipient, 1 ether);
        uint256 id = proposeOne();
        require(id == 0 && wallet.nextId() == 1);
        (address to, uint256 amount, uint256 count, bool done) = wallet.request(id);
        require(to == recipient && amount == 1 ether && count == 0 && !done);
        require(!wallet.approved(id, first));
    }

    function testTwoApprovalsAndExecution() external {
        uint256 id = proposeOne();
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(11, wallet.approvalDigest(id));
        vm.expectEmit(true, true, false, true, address(wallet));
        emit Approved(id, first, 1);
        wallet.approve(id, v, r, s);
        signAndApprove(id, 22);
        require(wallet.approved(id, first) && wallet.approved(id, second));
        uint256 beforeBalance = recipient.balance;
        vm.expectEmit(true, true, false, true, address(wallet));
        emit Executed(id, recipient, 1 ether);
        wallet.execute(id);
        require(recipient.balance == beforeBalance + 1 ether);
        (,, uint256 count, bool done) = wallet.request(id);
        require(count == 2 && done);
    }

    function testOnlySignerCanProposeAndRecipientMustBeNonzero() external {
        vm.expectRevert(IContract.NotSigner.selector);
        wallet.propose(recipient, 1);
        vm.prank(second);
        vm.expectRevert(IContract.BadRecipient.selector);
        wallet.propose(payable(address(0)), 1);
        require(wallet.nextId() == 0);
    }

    function testUnknownAndInsufficientApprovals() external {
        vm.expectRevert(IContract.UnknownRequest.selector);
        wallet.execute(0);
        uint256 id = proposeOne();
        signAndApprove(id, 11);
        vm.expectRevert(IContract.InsufficientApprovals.selector);
        wallet.execute(id);
        (,,, bool done) = wallet.request(id);
        require(!done);
    }

    function testInvalidAndDuplicateApproval() external {
        uint256 id = proposeOne();
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(33, wallet.approvalDigest(id));
        vm.expectRevert(IContract.InvalidSignature.selector);
        wallet.approve(id, v, r, s);
        (v, r, s) = vm.sign(11, wallet.approvalDigest(id));
        wallet.approve(id, v, r, s);
        vm.expectRevert(IContract.DuplicateApproval.selector);
        wallet.approve(id, v, r, s);
    }

    function testExecutedRequestCannotBeUsedAgain() external {
        uint256 id = proposeOne();
        signAndApprove(id, 11);
        signAndApprove(id, 22);
        wallet.execute(id);
        vm.expectRevert(IContract.AlreadyExecuted.selector);
        wallet.execute(id);
        vm.expectRevert(IContract.AlreadyExecuted.selector);
        wallet.approve(id, 27, bytes32(0), bytes32(0));
    }

    function testPaymentFailureRetainsPendingState() external {
        vm.prank(second);
        uint256 id = wallet.propose(recipient, 6 ether);
        signAndApprove(id, 11);
        signAndApprove(id, 22);
        vm.expectRevert(IContract.TransferFailed.selector);
        wallet.execute(id);
        (,, uint256 count, bool done) = wallet.request(id);
        require(count == 2 && !done);
    }

    function testBadConstructorConfiguration() external {
        address[] memory accounts = new address[](2);
        accounts[0] = first;
        accounts[1] = first;
        vm.expectRevert(IContract.BadConfiguration.selector);
        new OrioleConsensusWallet(accounts, 2);
    }
}
