// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BriarKnotStageEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RejectingBeneficiary {
    function request(BriarKnotStageEscrow escrow, bytes32 id) external {
        escrow.request(id);
    }
    receive() external payable { revert(); }
}

contract WillowStageFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Created(bytes32 indexed id, address indexed payer, address indexed beneficiary, uint256 amount);
    event Accepted(bytes32 indexed id);
    event Requested(bytes32 indexed id);
    event Paid(bytes32 indexed id, address indexed beneficiary, uint256 amount);

    receive() external payable {}

    function testCreateAndEmit() external {
        BriarKnotStageEscrow e = new BriarKnotStageEscrow();
        vm.deal(address(this), 2 ether);
        bytes32 id = bytes32(uint256(1));
        vm.expectEmit(true, true, true, true, address(e));
        emit Created(id, address(this), address(0xBEEF), 2 ether);
        e.create{value: 2 ether}(id, address(0xBEEF));
        (address payer, address beneficiary, uint256 amount, uint8 status) = e.milestone(id);
        require(payer == address(this) && beneficiary == address(0xBEEF));
        require(amount == 2 ether && status == 1 && address(e).balance == 2 ether);
    }

    function testFullFlowAndEvents() external {
        BriarKnotStageEscrow e = new BriarKnotStageEscrow();
        address beneficiary = address(0xBEEF);
        bytes32 id = bytes32(uint256(2));
        vm.deal(address(this), 1 ether);
        e.create{value: 1 ether}(id, beneficiary);
        vm.expectEmit(true, false, false, true, address(e));
        emit Accepted(id);
        e.accept(id);
        vm.expectEmit(true, false, false, true, address(e));
        emit Requested(id);
        vm.prank(beneficiary);
        e.request(id);
        (,,, uint8 requested) = e.milestone(id);
        require(requested == 3);
        uint256 beforeBalance = beneficiary.balance;
        vm.expectEmit(true, true, false, true, address(e));
        emit Paid(id, beneficiary, 1 ether);
        vm.prank(address(0xCAFE));
        e.execute(id);
        (,,, uint8 paid) = e.milestone(id);
        require(paid == 4 && beneficiary.balance == beforeBalance + 1 ether);
        require(address(e).balance == 0);
    }

    function testMultipleIndependentMilestones() external {
        BriarKnotStageEscrow e = new BriarKnotStageEscrow();
        address payer = address(0x1234);
        address beneficiary = address(0x5678);
        vm.deal(address(this), 1 ether);
        vm.deal(payer, 2 ether);
        e.create{value: 1 ether}(bytes32(uint256(1)), address(this));
        vm.prank(payer);
        e.create{value: 2 ether}(bytes32(uint256(2)), beneficiary);
        vm.prank(payer);
        e.accept(bytes32(uint256(2)));
        vm.prank(beneficiary);
        e.request(bytes32(uint256(2)));
        e.execute(bytes32(uint256(2)));
        (address p,, uint256 amount, uint8 status) = e.milestone(bytes32(uint256(1)));
        require(p == address(this) && amount == 1 ether && status == 1);
        require(address(e).balance == 1 ether);
    }

    function testCreateValidationAndDuplicate() external {
        BriarKnotStageEscrow e = new BriarKnotStageEscrow();
        bytes32 id = bytes32(uint256(3));
        vm.expectRevert(IContract.InvalidBeneficiary.selector);
        e.create(id, address(0));
        vm.expectRevert(IContract.ZeroAmount.selector);
        e.create(id, address(this));
        vm.deal(address(this), 2 ether);
        e.create{value: 1 ether}(id, address(this));
        vm.expectRevert(IContract.AlreadyExists.selector);
        e.create{value: 1 ether}(id, address(this));
    }

    function testUnknownAndAuthorization() external {
        BriarKnotStageEscrow e = new BriarKnotStageEscrow();
        bytes32 id = bytes32(uint256(4));
        vm.expectRevert(IContract.UnknownMilestone.selector);
        e.accept(id);
        vm.expectRevert(IContract.UnknownMilestone.selector);
        e.request(id);
        vm.expectRevert(IContract.UnknownMilestone.selector);
        e.execute(id);
        (address p, address b, uint256 amount, uint8 status) = e.milestone(id);
        require(p == address(0) && b == address(0) && amount == 0 && status == 0);
        vm.deal(address(this), 1 ether);
        e.create{value: 1 ether}(id, address(0xBEEF));
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(address(0xCAFE));
        e.accept(id);
        vm.expectRevert(IContract.Unauthorized.selector);
        e.request(id);
    }

    function testStatusTransitionsEnforced() external {
        BriarKnotStageEscrow e = new BriarKnotStageEscrow();
        bytes32 id = bytes32(uint256(5));
        vm.deal(address(this), 1 ether);
        e.create{value: 1 ether}(id, address(this));
        vm.expectRevert(IContract.InvalidStatus.selector);
        e.request(id);
        vm.expectRevert(IContract.InvalidStatus.selector);
        e.execute(id);
        e.accept(id);
        vm.expectRevert(IContract.InvalidStatus.selector);
        e.accept(id);
        e.request(id);
        vm.expectRevert(IContract.InvalidStatus.selector);
        e.request(id);
        e.execute(id);
        vm.expectRevert(IContract.InvalidStatus.selector);
        e.execute(id);
        vm.deal(address(this), 1 ether);
        vm.expectRevert(IContract.AlreadyExists.selector);
        e.create{value: 1 ether}(id, address(this));
    }

    function testTransferFailurePreservesRequest() external {
        BriarKnotStageEscrow e = new BriarKnotStageEscrow();
        RejectingBeneficiary receiver = new RejectingBeneficiary();
        bytes32 id = bytes32(uint256(6));
        vm.deal(address(this), 1 ether);
        e.create{value: 1 ether}(id, address(receiver));
        e.accept(id);
        receiver.request(e, id);
        vm.expectRevert(IContract.TransferFailed.selector);
        e.execute(id);
        (,,, uint8 status) = e.milestone(id);
        require(status == 3 && address(e).balance == 1 ether);
    }
}
