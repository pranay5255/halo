// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WalnutMilestoneEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract WalnutMilestoneEscrowFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed client, uint256 amount);
    event MilestoneAdded(uint256 indexed index, uint256 amount);
    event MilestoneApproved(uint256 indexed index);
    event MilestoneReleased(uint256 indexed index, address indexed payee, uint256 gross, uint256 fee, uint256 payout);
    event Refunded(address indexed client, uint256 amount);

    address private client = address(0xC1);
    address private payee = address(0x9E);

    function _deploy() internal returns (WalnutMilestoneEscrow) {
        vm.deal(client, 100 ether);
        vm.deal(payee, 1 ether);
        return new WalnutMilestoneEscrow(client, payee);
    }

    function testConstructorStoresParties() external {
        WalnutMilestoneEscrow escrow = _deploy();
        require(escrow.client() == client);
        require(escrow.payee() == payee);
        require(escrow.deposited() == 0);
        require(escrow.totalPaid() == 0);
        require(escrow.feesCollected() == 0);
        require(escrow.milestoneCount() == 0);
    }

    function testConstructorZeroAddressReverts() external {
        try new WalnutMilestoneEscrow(address(0), payee) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
        try new WalnutMilestoneEscrow(client, address(0)) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
    }

    function testDepositCreditsClientAndEmits() external {
        WalnutMilestoneEscrow escrow = _deploy();
        vm.prank(client);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit Deposited(client, 10 ether);
        escrow.deposit{value: 10 ether}();
        require(escrow.deposited() == 10 ether);
        require(address(escrow).balance == 10 ether);
    }

    function testDepositByNonClientReverts() external {
        WalnutMilestoneEscrow escrow = _deploy();
        vm.prank(payee);
        try escrow.deposit{value: 1 ether}() { revert("expected NotClient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotClient.selector)));
        }
        require(escrow.deposited() == 0);
    }

    function testZeroDepositReverts() external {
        WalnutMilestoneEscrow escrow = _deploy();
        vm.prank(client);
        try escrow.deposit{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(escrow.deposited() == 0);
    }

    function testAddMilestoneAndApproveEmitEvents() external {
        WalnutMilestoneEscrow escrow = _deploy();
        vm.prank(client);
        escrow.deposit{value: 10 ether}();
        vm.prank(client);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit MilestoneAdded(0, 4 ether);
        escrow.addMilestone(4 ether);
        require(escrow.milestoneCount() == 1);
        (uint256 amount, bool approved, bool released) = escrow.milestone(0);
        require(amount == 4 ether && !approved && !released);
        vm.prank(client);
        vm.expectEmit(true, false, false, false, address(escrow));
        emit MilestoneApproved(0);
        escrow.approveMilestone(0);
        (, approved, ) = escrow.milestone(0);
        require(approved);
    }

    function testAddMilestoneBoundaryReverts() external {
        WalnutMilestoneEscrow escrow = _deploy();
        vm.prank(client);
        escrow.deposit{value: 1 ether}();
        vm.prank(client);
        try escrow.addMilestone(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        vm.prank(client);
        try escrow.addMilestone(2 ether) { revert("expected AllocationExceedsDeposit"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AllocationExceedsDeposit.selector)));
        }
        vm.prank(payee);
        try escrow.addMilestone(1 ether) { revert("expected NotClient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotClient.selector)));
        }
        require(escrow.milestoneCount() == 0);
    }

    function testApproveBoundaryReverts() external {
        WalnutMilestoneEscrow escrow = _deploy();
        vm.prank(client);
        escrow.deposit{value: 5 ether}();
        vm.prank(client);
        try escrow.approveMilestone(0) { revert("expected InvalidMilestone"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidMilestone.selector)));
        }
        vm.prank(client);
        escrow.addMilestone(5 ether);
        vm.prank(client);
        escrow.approveMilestone(0);
        vm.prank(client);
        try escrow.approveMilestone(0) { revert("expected MilestoneAlreadyApproved"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneAlreadyApproved.selector)));
        }
    }

    function testReleasePaysPayeeWithTieredFeeAndEmits() external {
        WalnutMilestoneEscrow escrow = _deploy();
        vm.prank(client);
        escrow.deposit{value: 30 ether}();
        vm.prank(client);
        escrow.addMilestone(12 ether);
        vm.prank(client);
        escrow.addMilestone(12 ether);
        vm.prank(client);
        escrow.approveMilestone(0);
        vm.prank(client);
        escrow.approveMilestone(1);

        uint256 payeeBefore = payee.balance;
        vm.prank(payee);
        vm.expectEmit(true, true, false, true, address(escrow));
        emit MilestoneReleased(0, payee, 12 ether, 0, 12 ether);
        escrow.releaseMilestone(0);
        require(payee.balance == payeeBefore + 12 ether);
        require(escrow.totalPaid() == 12 ether);
        require(escrow.feesCollected() == 0);

        vm.prank(payee);
        vm.expectEmit(true, true, false, true, address(escrow));
        emit MilestoneReleased(1, payee, 12 ether, 0.03 ether, 11.97 ether);
        escrow.releaseMilestone(1);
        require(payee.balance == payeeBefore + 23.97 ether);
        require(escrow.totalPaid() == 24 ether);
        require(escrow.feesCollected() == 0.03 ether);
        (, , bool released) = escrow.milestone(1);
        require(released);
    }

    function testReleaseBoundaryReverts() external {
        WalnutMilestoneEscrow escrow = _deploy();
        vm.prank(client);
        escrow.deposit{value: 10 ether}();
        vm.prank(client);
        escrow.addMilestone(5 ether);

        vm.prank(client);
        try escrow.releaseMilestone(0) { revert("expected NotPayee"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotPayee.selector)));
        }

        vm.prank(payee);
        try escrow.releaseMilestone(0) { revert("expected MilestoneNotApproved"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotApproved.selector)));
        }

        vm.prank(payee);
        try escrow.releaseMilestone(1) { revert("expected InvalidMilestone"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidMilestone.selector)));
        }

        vm.prank(client);
        escrow.approveMilestone(0);
        vm.prank(payee);
        escrow.releaseMilestone(0);
        vm.prank(payee);
        try escrow.releaseMilestone(0) { revert("expected MilestoneAlreadyReleased"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneAlreadyReleased.selector)));
        }
        require(escrow.totalPaid() == 5 ether);
    }

    function testRefundReturnsUnreleasedBalanceAndEmits() external {
        WalnutMilestoneEscrow escrow = _deploy();
        vm.prank(client);
        escrow.deposit{value: 10 ether}();
        vm.prank(client);
        escrow.addMilestone(4 ether);
        vm.prank(client);
        escrow.approveMilestone(0);
        vm.prank(payee);
        escrow.releaseMilestone(0);

        uint256 clientBefore = client.balance;
        vm.prank(client);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit Refunded(client, 6 ether);
        escrow.refund();
        require(client.balance == clientBefore + 6 ether);
        require(escrow.deposited() == 4 ether);
        require(address(escrow).balance == 0);

        vm.prank(client);
        try escrow.refund() { revert("expected NoRefundAvailable"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoRefundAvailable.selector)));
        }
    }

    function testRefundByNonClientReverts() external {
        WalnutMilestoneEscrow escrow = _deploy();
        vm.prank(client);
        escrow.deposit{value: 3 ether}();
        vm.prank(payee);
        try escrow.refund() { revert("expected NotClient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotClient.selector)));
        }
    }

    function testFeeTierSchedule() external {
        WalnutMilestoneEscrow escrow = _deploy();
        require(escrow.feeBps(0) == 0);
        require(escrow.feeBps(10 ether) == 0);
        require(escrow.feeBps(10 ether + 1 wei) == 25);
        require(escrow.feeBps(100 ether) == 25);
        require(escrow.feeBps(100 ether + 1 wei) == 75);
    }
}
