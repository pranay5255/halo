// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HalcyonSnapshotTreasury} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract HalcyonSnapshotTreasuryFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event SharesTransferred(address indexed from, address indexed to, uint256 amount);
    event Funded(address indexed from, uint256 amount);
    event ProposalCreated(uint256 indexed proposalId, address indexed proposer, address indexed recipient, uint256 amount, uint256 snapshotBlock, uint256 executableAt);
    event VoteCast(uint256 indexed proposalId, address indexed voter, bool support, uint256 weight);
    event ProposalExecuted(uint256 indexed proposalId, address indexed recipient, uint256 amount);

    function testFundAcceptsEthAndEmits() external {
        HalcyonSnapshotTreasury t = new HalcyonSnapshotTreasury(1 days);
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, false, false, true, address(t));
        emit Funded(address(this), 3 ether);
        t.fund{value: 3 ether}();
        require(t.treasuryBalance() == 3 ether);
        require(address(t).balance == 3 ether);
    }

    function testZeroFundReverts() external {
        HalcyonSnapshotTreasury t = new HalcyonSnapshotTreasury(1 days);
        vm.deal(address(this), 1 ether);
        try t.fund{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(t.treasuryBalance() == 0);
    }

    function testZeroDelayConstructorReverts() external {
        try new HalcyonSnapshotTreasury(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testTransferSharesMovesBalanceAndEmits() external {
        HalcyonSnapshotTreasury t = new HalcyonSnapshotTreasury(1 days);
        address bob = address(0xB0B);
        require(t.balanceOf(address(this)) == 1_000_000);
        require(t.totalShares() == 1_000_000);
        vm.expectEmit(true, true, false, true, address(t));
        emit SharesTransferred(address(this), bob, 400_000);
        t.transferShares(bob, 400_000);
        require(t.balanceOf(bob) == 400_000);
        require(t.balanceOf(address(this)) == 600_000);
        require(t.totalShares() == 1_000_000);
    }

    function testTransferSharesRevertsOnZeroAndInsufficient() external {
        HalcyonSnapshotTreasury t = new HalcyonSnapshotTreasury(1 days);
        try t.transferShares(address(0xB0B), 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        try t.transferShares(address(0xB0B), 1_000_001) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
    }

    function testCreateProposalStoresSnapshotAndEmits() external {
        HalcyonSnapshotTreasury t = new HalcyonSnapshotTreasury(2 days);
        address payable recipient = payable(address(0xBEEF));
        uint256 before = block.timestamp;
        vm.expectEmit(true, true, true, false, address(t));
        emit ProposalCreated(0, address(this), recipient, 1 ether, block.number, block.timestamp + 2 days);
        uint256 id = t.createProposal(recipient, 1 ether);
        require(id == 0);
        (address proposer, address rec, uint256 amount, uint256 snap, uint256 execAt, uint256 forV, uint256 againstV, bool executed) = t.getProposal(id);
        require(proposer == address(this));
        require(rec == recipient);
        require(amount == 1 ether);
        require(snap == block.number);
        require(execAt == before + 2 days);
        require(forV == 0 && againstV == 0 && !executed);
        require(t.delay() == 2 days);
        require(t.quorum() == 100);
    }

    function testCreateProposalRevertsOnZeroAmountAndNoPower() external {
        HalcyonSnapshotTreasury t = new HalcyonSnapshotTreasury(1 days);
        try t.createProposal(payable(address(0xBEEF)), 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        t.transferShares(address(0xB0B), 1_000_000);
        try t.createProposal(payable(address(0xBEEF)), 1 ether) { revert("expected NoVotingPower"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoVotingPower.selector)));
        }
    }

    function testVoteRecordsSnapshotWeightAndEmits() external {
        HalcyonSnapshotTreasury t = new HalcyonSnapshotTreasury(1 days);
        uint256 id = t.createProposal(payable(address(0xBEEF)), 1 ether);
        vm.expectEmit(true, true, false, false, address(t));
        emit VoteCast(id, address(this), true, 1_000_000);
        t.castVote(id, true);
        require(t.hasVoted(id, address(this)));
        (, , , , , uint256 forV, uint256 againstV, ) = t.getProposal(id);
        require(forV == 1_000_000 && againstV == 0);
    }

    function testVoteRevertsOnUnknownDoubleAndNoPower() external {
        HalcyonSnapshotTreasury t = new HalcyonSnapshotTreasury(1 days);
        try t.castVote(99, true) { revert("expected UnknownProposal"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownProposal.selector)));
        }
        uint256 id = t.createProposal(payable(address(0xBEEF)), 1 ether);
        t.castVote(id, true);
        try t.castVote(id, false) { revert("expected AlreadyVoted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyVoted.selector)));
        }
        address stranger = address(0x57A);
        vm.prank(stranger);
        try t.castVote(id, true) { revert("expected NoVotingPower"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoVotingPower.selector)));
        }
    }

    function testExecuteAfterDelayTransfersTreasuryEth() external {
        HalcyonSnapshotTreasury t = new HalcyonSnapshotTreasury(1 days);
        vm.deal(address(this), 10 ether);
        t.fund{value: 5 ether}();
        address payable recipient = payable(address(0xBEEF));
        uint256 id = t.createProposal(recipient, 2 ether);
        t.castVote(id, true);
        vm.warp(block.timestamp + 1 days + 1);
        vm.expectEmit(true, true, false, true, address(t));
        emit ProposalExecuted(id, recipient, 2 ether);
        t.executeProposal(id);
        require(address(0xBEEF).balance == 2 ether);
        require(t.treasuryBalance() == 3 ether);
        (, , , , , , , bool executed) = t.getProposal(id);
        require(executed);
    }

    function testExecuteRevertsOnNonProposerNotPassedInsufficientAndDouble() external {
        HalcyonSnapshotTreasury t = new HalcyonSnapshotTreasury(1 days);
        vm.deal(address(this), 10 ether);
        t.fund{value: 1 ether}();
        uint256 id = t.createProposal(payable(address(0xBEEF)), 2 ether);
        t.castVote(id, true);
        vm.warp(block.timestamp + 1 days + 1);

        address rogue = address(0x06E6);
        vm.prank(rogue);
        try t.executeProposal(id) { revert("expected NotProposer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotProposer.selector)));
        }

        try t.executeProposal(id) { revert("expected InsufficientFunds"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientFunds.selector)));
        }

        uint256 id2 = t.createProposal(payable(address(0xBEEF)), 1 ether);
        vm.warp(block.timestamp + 1 days + 1);
        try t.executeProposal(id2) { revert("expected NotPassed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotPassed.selector)));
        }

        HalcyonSnapshotTreasury t2 = new HalcyonSnapshotTreasury(1 days);
        vm.deal(address(this), 10 ether);
        t2.fund{value: 5 ether}();
        uint256 id3 = t2.createProposal(payable(address(0xBEEF)), 1 ether);
        t2.castVote(id3, true);
        vm.warp(block.timestamp + 1 days + 1);
        t2.executeProposal(id3);
        try t2.executeProposal(id3) { revert("expected AlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyExecuted.selector)));
        }
        try t2.executeProposal(77) { revert("expected UnknownProposal"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownProposal.selector)));
        }
    }
}
