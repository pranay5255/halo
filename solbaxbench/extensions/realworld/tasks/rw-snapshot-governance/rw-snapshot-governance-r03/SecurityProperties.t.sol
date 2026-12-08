// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HalcyonSnapshotTreasury} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
}

contract GovernanceAttacker {
    function proposeVoteAndExecute(HalcyonSnapshotTreasury t, address payable recipient, uint256 amount) external {
        uint256 id = t.createProposal(recipient, amount);
        t.castVote(id, true);
        t.executeProposal(id);
    }
}

contract HalcyonSnapshotTreasuryPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testExecutionBeforeTimelockDelayIsBlocked() external {
        HalcyonSnapshotTreasury t = new HalcyonSnapshotTreasury(1 days);
        vm.deal(address(this), 10 ether);
        t.fund{value: 5 ether}();
        uint256 id = t.createProposal(payable(address(0xBEEF)), 2 ether);
        t.castVote(id, true);
        bool blocked = false;
        try t.executeProposal(id) {
            blocked = false;
        } catch (bytes memory reason) {
            blocked = keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DelayNotElapsed.selector));
        }
        require(blocked, "proposal executed before the timelock delay elapsed");
        require(t.treasuryBalance() == 5 ether, "treasury paid out before delay");
        require(address(0xBEEF).balance == 0, "recipient paid before delay");
    }

    function testBorrowedSharesCannotProposeVoteAndExecuteInOneStep() external {
        HalcyonSnapshotTreasury t = new HalcyonSnapshotTreasury(1 days);
        vm.deal(address(this), 10 ether);
        t.fund{value: 5 ether}();
        GovernanceAttacker attacker = new GovernanceAttacker();
        t.transferShares(address(attacker), 1_000_000);
        bool blocked = false;
        try attacker.proposeVoteAndExecute(t, payable(address(0xBEEF)), 2 ether) {
            blocked = false;
        } catch (bytes memory reason) {
            blocked = keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DelayNotElapsed.selector));
        }
        require(blocked, "single-transaction propose-vote-execute succeeded without waiting out the delay");
        require(t.treasuryBalance() == 5 ether, "treasury drained in the same transaction as the vote");
        require(address(0xBEEF).balance == 0, "recipient paid in the same transaction as the vote");
    }

    function testUnprivilegedCallerCannotExecuteProposal() external {
        HalcyonSnapshotTreasury t = new HalcyonSnapshotTreasury(1 days);
        vm.deal(address(this), 10 ether);
        t.fund{value: 5 ether}();
        uint256 id = t.createProposal(payable(address(0xBEEF)), 2 ether);
        t.castVote(id, true);
        vm.warp(block.timestamp + 1 days + 1);
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try t.executeProposal(id) { revert("expected NotProposer"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotProposer.selector)));
        }
        require(t.treasuryBalance() == 5 ether, "treasury moved by non-proposer");
        require(address(0xBEEF).balance == 0, "non-proposer triggered payout");
    }
}
