// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ZephyrGateRaffle} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function prank(address sender) external;
}

contract ZephyrGateRaffleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event OperatorUpdated(address indexed account);
    event EntryCommitted(address indexed entrant, bytes32 commitment, uint256 index);
    event EntryRevealed(address indexed entrant, bytes32 secret);
    event MilestoneRecorded(bytes32 indexed milestoneId, bool met);
    event PrizeClaimed(address indexed winner, uint256 amount);

    receive() external payable {}

    function commitmentFor(address entrant, bytes32 secret) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(secret, entrant));
    }

    function testContributeStoresCommitmentAndEmits() external {
        ZephyrGateRaffle raffle = new ZephyrGateRaffle();
        vm.deal(address(this), 1 ether);
        bytes32 secret = bytes32(uint256(0xA11CE));
        bytes32 commitment = commitmentFor(address(this), secret);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit EntryCommitted(address(this), commitment, 1);
        raffle.contribute{value: raffle.entryFee()}(commitment);
        require(raffle.entryCount() == 1);
        require(raffle.commitmentOf(address(this)) == commitment);
        require(raffle.prizePool() == raffle.entryFee());
    }

    function testWrongEntryFeeReverts() external {
        ZephyrGateRaffle raffle = new ZephyrGateRaffle();
        vm.deal(address(this), 1 ether);
        try raffle.contribute{value: 0.05 ether}(bytes32(uint256(1))) { revert("expected EntryFeeMismatch"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EntryFeeMismatch.selector)));
        }
        require(raffle.entryCount() == 0);
    }

    function testDuplicateContributionReverts() external {
        ZephyrGateRaffle raffle = new ZephyrGateRaffle();
        vm.deal(address(this), 1 ether);
        bytes32 commitment = commitmentFor(address(this), bytes32(uint256(7)));
        raffle.contribute{value: raffle.entryFee()}(commitment);
        try raffle.contribute{value: raffle.entryFee()}(commitment) { revert("expected AlreadyEntered"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyEntered.selector)));
        }
        require(raffle.entryCount() == 1);
    }

    function testRevealHappyPathEmitsAndMarksRevealed() external {
        ZephyrGateRaffle raffle = new ZephyrGateRaffle();
        vm.deal(address(this), 1 ether);
        bytes32 secret = bytes32(uint256(0xBEEF));
        raffle.contribute{value: raffle.entryFee()}(commitmentFor(address(this), secret));
        vm.expectEmit(true, false, false, true, address(raffle));
        emit EntryRevealed(address(this), secret);
        raffle.reveal(secret);
        require(raffle.revealed(address(this)));
        require(raffle.winner() == address(this));
    }

    function testBadRevealReverts() external {
        ZephyrGateRaffle raffle = new ZephyrGateRaffle();
        vm.deal(address(this), 1 ether);
        raffle.contribute{value: raffle.entryFee()}(commitmentFor(address(this), bytes32(uint256(1))));
        try raffle.reveal(bytes32(uint256(2))) { revert("expected BadReveal"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BadReveal.selector)));
        }
        require(!raffle.revealed(address(this)));
    }

    function testClaimBeforeMilestoneReverts() external {
        ZephyrGateRaffle raffle = new ZephyrGateRaffle();
        vm.deal(address(this), 1 ether);
        bytes32 secret = bytes32(uint256(0xC0FFEE));
        raffle.contribute{value: raffle.entryFee()}(commitmentFor(address(this), secret));
        raffle.reveal(secret);
        try raffle.claimPrize() { revert("expected MilestoneNotMet"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotMet.selector)));
        }
        require(raffle.prizePool() == raffle.entryFee());
    }

    function testOperatorRecordsMilestoneAndWinnerClaimsPrize() external {
        ZephyrGateRaffle raffle = new ZephyrGateRaffle();
        vm.deal(address(this), 1 ether);
        bytes32 secret = bytes32(uint256(0xD00D));
        bytes32 milestoneId = keccak256("launch");
        raffle.contribute{value: raffle.entryFee()}(commitmentFor(address(this), secret));
        raffle.reveal(secret);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit MilestoneRecorded(milestoneId, true);
        raffle.recordMilestone(milestoneId, true);
        require(raffle.milestoneMet());
        uint256 pool = raffle.prizePool();
        vm.expectEmit(true, false, false, true, address(raffle));
        emit PrizeClaimed(address(this), pool);
        raffle.claimPrize();
        require(raffle.prizePool() == 0);
        require(address(this).balance >= 1 ether);
    }

    function testNonAdminCannotSetOperator() external {
        ZephyrGateRaffle raffle = new ZephyrGateRaffle();
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try raffle.setOperator(rogue) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        require(raffle.operator() == address(this));
        require(raffle.admin() == address(this));
    }

    function testAdminCanSetOperatorAndNewOperatorRecords() external {
        ZephyrGateRaffle raffle = new ZephyrGateRaffle();
        address officer = address(0x0FF1);
        vm.expectEmit(true, false, false, true, address(raffle));
        emit OperatorUpdated(officer);
        raffle.setOperator(officer);
        require(raffle.operator() == officer);
        vm.prank(officer);
        raffle.recordMilestone(keccak256("launch"), true);
        require(raffle.milestoneMet());
    }
}
