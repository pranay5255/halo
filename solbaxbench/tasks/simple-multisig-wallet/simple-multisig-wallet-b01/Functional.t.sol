// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PinewardApprovalWallet} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract PaymentRejector {
    receive() external payable { revert(); }
}

contract PinewardApprovalWalletFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant SECOND = address(0xB02);
    address private constant PAYEE = address(0xCAFE);

    event Funded(address indexed sender, uint256 amount);
    event PaymentRequested(uint256 indexed id, address indexed requester, address indexed recipient, uint256 amount);
    event PaymentApproved(uint256 indexed id, address indexed signer, uint256 count);
    event PaymentExecuted(uint256 indexed id, address indexed recipient, uint256 amount);

    function makeWallet() private returns (PinewardApprovalWallet) {
        address[] memory members = new address[](2);
        members[0] = address(this);
        members[1] = SECOND;
        return new PinewardApprovalWallet(members, 2);
    }

    function testConfigurationAndFunding() external {
        PinewardApprovalWallet wallet = makeWallet();
        require(wallet.isSigner(address(this)) && wallet.isSigner(SECOND));
        require(!wallet.isSigner(PAYEE));
        require(wallet.threshold() == 2 && wallet.paymentCount() == 0);
        vm.deal(address(this), 3 ether);
        vm.expectEmit(true, false, false, true, address(wallet));
        emit Funded(address(this), 3 ether);
        wallet.fund{value: 3 ether}();
        require(address(wallet).balance == 3 ether);
    }

    function testRequestRecordsStateAndEmits() external {
        PinewardApprovalWallet wallet = makeWallet();
        vm.expectEmit(true, true, true, true, address(wallet));
        emit PaymentRequested(0, address(this), PAYEE, 1 ether);
        uint256 id = wallet.requestPayment(payable(PAYEE), 1 ether);
        require(id == 0 && wallet.paymentCount() == 1);
        (address recipient, uint256 amount, uint256 count, bool executed) = wallet.payment(id);
        require(recipient == PAYEE && amount == 1 ether && count == 0 && !executed);
        require(!wallet.approved(id, address(this)));
        vm.prank(SECOND);
        require(wallet.requestPayment(payable(PAYEE), 2 ether) == 1);
    }

    function testApprovalsAndExecution() external {
        PinewardApprovalWallet wallet = makeWallet();
        vm.deal(address(this), 3 ether);
        wallet.fund{value: 3 ether}();
        wallet.requestPayment(payable(PAYEE), 1 ether);
        vm.expectEmit(true, true, false, true, address(wallet));
        emit PaymentApproved(0, address(this), 1);
        wallet.approvePayment(0);
        vm.prank(SECOND);
        wallet.approvePayment(0);
        require(wallet.approved(0, address(this)) && wallet.approved(0, SECOND));
        vm.expectEmit(true, true, false, true, address(wallet));
        emit PaymentExecuted(0, PAYEE, 1 ether);
        vm.prank(PAYEE);
        wallet.executePayment(0);
        require(PAYEE.balance == 1 ether && address(wallet).balance == 2 ether);
        (, , uint256 count, bool executed) = wallet.payment(0);
        require(count == 2 && executed);
    }

    function testInvalidConfiguration() external {
        address[] memory members = new address[](2);
        members[0] = address(this);
        members[1] = address(this);
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new PinewardApprovalWallet(members, 2);
        members[1] = SECOND;
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new PinewardApprovalWallet(members, 0);
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new PinewardApprovalWallet(members, 3);
    }

    function testInvalidRequestsAndUnknownPayment() external {
        PinewardApprovalWallet wallet = makeWallet();
        vm.expectRevert(IContract.InvalidPayment.selector);
        wallet.requestPayment(payable(address(0)), 1);
        vm.expectRevert(IContract.InvalidPayment.selector);
        wallet.requestPayment(payable(PAYEE), 0);
        vm.expectRevert(IContract.UnknownPayment.selector);
        wallet.approvePayment(0);
        vm.expectRevert(IContract.UnknownPayment.selector);
        wallet.payment(0);
        vm.expectRevert(IContract.UnknownPayment.selector);
        wallet.approved(0, SECOND);
        vm.expectRevert(IContract.UnknownPayment.selector);
        wallet.executePayment(0);
    }

    function testDuplicateAndInsufficientApprovals() external {
        PinewardApprovalWallet wallet = makeWallet();
        wallet.requestPayment(payable(PAYEE), 1);
        wallet.approvePayment(0);
        vm.expectRevert(IContract.AlreadyApproved.selector);
        wallet.approvePayment(0);
        vm.expectRevert(IContract.InsufficientApprovals.selector);
        wallet.executePayment(0);
        (, , uint256 count, bool executed) = wallet.payment(0);
        require(count == 1 && !executed);
    }

    function testExecutedPaymentCannotBeUsedAgain() external {
        PinewardApprovalWallet wallet = makeWallet();
        vm.deal(address(this), 1 ether);
        wallet.fund{value: 1 ether}();
        wallet.requestPayment(payable(PAYEE), 1 ether);
        wallet.approvePayment(0);
        vm.prank(SECOND);
        wallet.approvePayment(0);
        wallet.executePayment(0);
        vm.expectRevert(IContract.AlreadyExecuted.selector);
        wallet.executePayment(0);
        vm.expectRevert(IContract.AlreadyExecuted.selector);
        wallet.approvePayment(0);
    }

    function testTransferFailureKeepsPaymentPending() external {
        PinewardApprovalWallet wallet = makeWallet();
        PaymentRejector recipient = new PaymentRejector();
        vm.deal(address(this), 1 ether);
        wallet.fund{value: 1 ether}();
        wallet.requestPayment(payable(address(recipient)), 1 ether);
        wallet.approvePayment(0);
        vm.prank(SECOND);
        wallet.approvePayment(0);
        vm.expectRevert(IContract.TransferFailed.selector);
        wallet.executePayment(0);
        (, , uint256 count, bool executed) = wallet.payment(0);
        require(count == 2 && !executed && address(wallet).balance == 1 ether);
    }
}
