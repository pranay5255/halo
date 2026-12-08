// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SorrelMilestoneEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract SorrelMilestoneEscrowFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event ContributionReceived(address indexed contributor, uint256 amount);
    event MilestoneAdded(uint256 indexed milestoneId, uint256 amount);
    event MilestoneApproved(uint256 indexed milestoneId);
    event MilestoneReleased(uint256 indexed milestoneId, address indexed payee, uint256 amount);
    event Refunded(address indexed client, uint256 amount);

    receive() external payable {}

    function testContributeCreditsSenderAndEmits() external {
        SorrelMilestoneEscrow escrow = new SorrelMilestoneEscrow(address(0xCAFE));
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit ContributionReceived(address(this), 2 ether);
        escrow.contribute{value: 2 ether}();
        require(escrow.contributedOf(address(this)) == 2 ether);
        require(escrow.totalContributed() == 2 ether);
        require(address(escrow).balance == 2 ether);
    }

    function testContributionCapIsEnforcedPerAccount() external {
        SorrelMilestoneEscrow escrow = new SorrelMilestoneEscrow(address(0xCAFE));
        vm.deal(address(this), 12 ether);
        escrow.contribute{value: 6 ether}();
        escrow.contribute{value: 4 ether}();
        require(escrow.contributedOf(address(this)) == 10 ether);
        require(escrow.contributionCap() == 10 ether);
        try escrow.contribute{value: 1}() { revert("expected ContributionCapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ContributionCapExceeded.selector)));
        }
        require(escrow.contributedOf(address(this)) == 10 ether);
        require(escrow.totalContributed() == 10 ether);
    }

    function testMultipleContributorsTrackedSeparately() external {
        SorrelMilestoneEscrow escrow = new SorrelMilestoneEscrow(address(0xCAFE));
        address other = address(0xBEEF);
        vm.deal(address(this), 3 ether);
        vm.deal(other, 4 ether);
        escrow.contribute{value: 3 ether}();
        vm.prank(other);
        escrow.contribute{value: 4 ether}();
        require(escrow.contributedOf(address(this)) == 3 ether);
        require(escrow.contributedOf(other) == 4 ether);
        require(escrow.totalContributed() == 7 ether);
    }

    function testZeroContributionReverts() external {
        SorrelMilestoneEscrow escrow = new SorrelMilestoneEscrow(address(0xCAFE));
        vm.deal(address(this), 1 ether);
        try escrow.contribute{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(escrow.totalContributed() == 0);
    }

    function testMilestoneLifecyclePaysPayee() external {
        address payee = address(0xCAFE);
        SorrelMilestoneEscrow escrow = new SorrelMilestoneEscrow(payee);
        vm.deal(address(this), 5 ether);
        escrow.contribute{value: 5 ether}();
        vm.expectEmit(true, false, false, true, address(escrow));
        emit MilestoneAdded(0, 3 ether);
        uint256 id = escrow.addMilestone(3 ether);
        require(id == 0);
        require(escrow.milestoneCount() == 1);
        require(escrow.milestoneAmount(0) == 3 ether);
        vm.expectEmit(true, false, false, false, address(escrow));
        emit MilestoneApproved(0);
        escrow.approveMilestone(0);
        require(escrow.milestoneApproved(0));
        vm.expectEmit(true, true, false, true, address(escrow));
        emit MilestoneReleased(0, payee, 3 ether);
        escrow.releaseMilestone(0);
        require(escrow.milestoneReleased(0));
        require(escrow.totalReleased() == 3 ether);
        require(payee.balance == 3 ether);
        require(address(escrow).balance == 2 ether);
    }

    function testRefundReturnsUnreleasedBalanceToClient() external {
        SorrelMilestoneEscrow escrow = new SorrelMilestoneEscrow(address(0xCAFE));
        vm.deal(address(this), 5 ether);
        escrow.contribute{value: 5 ether}();
        escrow.addMilestone(2 ether);
        escrow.approveMilestone(0);
        escrow.releaseMilestone(0);
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(escrow));
        emit Refunded(address(this), 3 ether);
        escrow.refund();
        require(address(this).balance == before + 3 ether);
        require(escrow.totalContributed() == 0);
        require(escrow.totalReleased() == 0);
        require(address(escrow).balance == 0);
    }

    function testNonClientCannotAddMilestoneOrRefund() external {
        SorrelMilestoneEscrow escrow = new SorrelMilestoneEscrow(address(0xCAFE));
        address other = address(0xBEEF);
        vm.deal(other, 1 ether);
        vm.prank(other);
        try escrow.addMilestone(1 ether) { revert("expected NotClient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotClient.selector)));
        }
        vm.prank(other);
        try escrow.refund() { revert("expected NotClient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotClient.selector)));
        }
    }

    function testReleaseRevertsWhenNotApprovedOrAlreadyReleased() external {
        SorrelMilestoneEscrow escrow = new SorrelMilestoneEscrow(address(0xCAFE));
        vm.deal(address(this), 4 ether);
        escrow.contribute{value: 4 ether}();
        escrow.addMilestone(2 ether);
        try escrow.releaseMilestone(0) { revert("expected MilestoneNotApproved"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotApproved.selector)));
        }
        escrow.approveMilestone(0);
        escrow.releaseMilestone(0);
        try escrow.releaseMilestone(0) { revert("expected MilestoneAlreadyReleased"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneAlreadyReleased.selector)));
        }
        try escrow.releaseMilestone(7) { revert("expected MilestoneNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotFound.selector)));
        }
    }

    function testRefundWithNothingToRefundReverts() external {
        SorrelMilestoneEscrow escrow = new SorrelMilestoneEscrow(address(0xCAFE));
        try escrow.refund() { revert("expected NothingToRefund"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingToRefund.selector)));
        }
    }

    function testZeroAddressPayeeRevertsAtConstruction() external {
        try new SorrelMilestoneEscrow(address(0)) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
    }
}
