// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TulipCouncilTreasury} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function roll(uint256 newBlockNumber) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 revertData) external;
}

contract SnapshotToken {
    mapping(address => uint256) public balanceOf;
    uint256 public totalSupply;
    mapping(address => uint256[]) private ckBlocks;
    mapping(address => uint256[]) private ckVals;
    uint256[] private supBlocks;
    uint256[] private supVals;

    function _ck(address a) private {
        ckBlocks[a].push(block.number);
        ckVals[a].push(balanceOf[a]);
    }

    function _ckSupply() private {
        supBlocks.push(block.number);
        supVals.push(totalSupply);
    }

    function mint(address to, uint256 amt) external {
        balanceOf[to] += amt;
        totalSupply += amt;
        _ck(to);
        _ckSupply();
    }

    function transfer(address to, uint256 amt) external returns (bool) {
        balanceOf[msg.sender] -= amt;
        balanceOf[to] += amt;
        _ck(msg.sender);
        _ck(to);
        return true;
    }

    function transferFrom(address f, address t, uint256 amt) external returns (bool) {
        balanceOf[f] -= amt;
        balanceOf[t] += amt;
        _ck(f);
        _ck(t);
        return true;
    }

    function balanceOfAt(address a, uint256 b) external view returns (uint256) {
        uint256[] storage bs = ckBlocks[a];
        uint256[] storage vs = ckVals[a];
        uint256 r = 0;
        for (uint256 i = 0; i < bs.length; i++) {
            if (bs[i] <= b) r = vs[i];
            else break;
        }
        return r;
    }

    function totalSupplyAt(uint256 b) external view returns (uint256) {
        uint256 r = 0;
        for (uint256 i = 0; i < supBlocks.length; i++) {
            if (supBlocks[i] <= b) r = supVals[i];
            else break;
        }
        return r;
    }
}

contract SimpleAsset {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amt) external {
        balanceOf[to] += amt;
    }

    function transfer(address to, uint256 amt) external returns (bool) {
        balanceOf[msg.sender] -= amt;
        balanceOf[to] += amt;
        return true;
    }

    function transferFrom(address f, address t, uint256 amt) external returns (bool) {
        balanceOf[f] -= amt;
        balanceOf[t] += amt;
        return true;
    }

    function approve(address, uint256) external returns (bool) {
        return true;
    }
}

contract TulipCouncilTreasuryFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Funded(address indexed from, uint256 amount);
    event QuorumUpdated(uint256 bps);
    event Proposed(uint256 indexed id, address indexed proposer, address indexed recipient, uint256 amount, uint256 startBlock, uint256 endBlock, uint256 snapshotBlock);
    event Voted(uint256 indexed id, address indexed voter, bool support, uint256 power);
    event Executed(uint256 indexed id, address indexed recipient, uint256 amount);

    function testFundPullsAssetAndEmits() external {
        SnapshotToken token = new SnapshotToken();
        SimpleAsset asset = new SimpleAsset();
        TulipCouncilTreasury gov = new TulipCouncilTreasury(address(token), address(asset), 5000);
        asset.mint(address(this), 100e18);
        asset.approve(address(gov), 100e18);
        vm.expectEmit(true, false, false, true, address(gov));
        emit Funded(address(this), 40e18);
        gov.fund(40e18);
        require(asset.balanceOf(address(gov)) == 40e18);
        require(gov.owner() == address(this));
        require(gov.quorumBps() == 5000);
        require(address(gov.governanceToken()) == address(token));
        require(address(gov.asset()) == address(asset));
    }

    function testOwnerCanUpdateQuorum() external {
        SnapshotToken token = new SnapshotToken();
        SimpleAsset asset = new SimpleAsset();
        TulipCouncilTreasury gov = new TulipCouncilTreasury(address(token), address(asset), 5000);
        vm.expectEmit(false, false, false, true, address(gov));
        emit QuorumUpdated(7500);
        gov.setQuorumBps(7500);
        require(gov.quorumBps() == 7500);
    }

    function testProposeRecordsProposalAndEmits() external {
        SnapshotToken token = new SnapshotToken();
        SimpleAsset asset = new SimpleAsset();
        TulipCouncilTreasury gov = new TulipCouncilTreasury(address(token), address(asset), 5000);
        address recipient = address(0xBEEF);
        vm.roll(100);
        vm.expectEmit(true, true, true, true, address(gov));
        emit Proposed(1, address(this), recipient, 10e18, 100, 105, 100);
        uint256 id = gov.propose(recipient, 10e18, 5);
        require(id == 1);
        require(gov.proposalCount() == 1);
        (address proposer, address rec, uint256 amount, uint256 startB, uint256 endB, uint256 snapB, uint256 fv, uint256 av, bool exec) = gov.getProposal(id);
        require(proposer == address(this));
        require(rec == recipient);
        require(amount == 10e18);
        require(startB == 100 && endB == 105 && snapB == 100);
        require(fv == 0 && av == 0 && !exec);
    }

    function testVoteWithSnapshotPowerThenExecutePaysRecipient() external {
        SnapshotToken token = new SnapshotToken();
        SimpleAsset asset = new SimpleAsset();
        TulipCouncilTreasury gov = new TulipCouncilTreasury(address(token), address(asset), 5000);
        address holder = address(0xCAFE);
        address recipient = address(0xBEEF);
        token.mint(holder, 1000e18);
        asset.mint(address(this), 50e18);
        asset.approve(address(gov), 50e18);
        gov.fund(50e18);
        uint256 id = gov.propose(recipient, 30e18, 5);
        vm.expectEmit(true, true, false, true, address(gov));
        emit Voted(id, holder, true, 1000e18);
        vm.prank(holder);
        gov.castVote(id, true);
        require(gov.hasVoted(id, holder));
        vm.roll(block.number + 6);
        vm.expectEmit(true, true, false, true, address(gov));
        emit Executed(id, recipient, 30e18);
        gov.execute(id);
        require(asset.balanceOf(recipient) == 30e18);
        require(asset.balanceOf(address(gov)) == 20e18);
        (,,,,,, uint256 fv, uint256 av, bool exec) = gov.getProposal(id);
        require(fv == 1000e18 && av == 0 && exec);
    }

    function testAgainstMajorityBlocksExecution() external {
        SnapshotToken token = new SnapshotToken();
        SimpleAsset asset = new SimpleAsset();
        TulipCouncilTreasury gov = new TulipCouncilTreasury(address(token), address(asset), 1000);
        address holder = address(0xCAFE);
        token.mint(holder, 1000e18);
        asset.mint(address(this), 50e18);
        asset.approve(address(gov), 50e18);
        gov.fund(50e18);
        uint256 id = gov.propose(address(0xBEEF), 30e18, 5);
        vm.prank(holder);
        gov.castVote(id, false);
        vm.roll(block.number + 6);
        vm.expectRevert(IContract.ProposalFailed.selector);
        gov.execute(id);
        require(asset.balanceOf(address(gov)) == 50e18);
    }

    function testZeroFundReverts() external {
        SnapshotToken token = new SnapshotToken();
        SimpleAsset asset = new SimpleAsset();
        TulipCouncilTreasury gov = new TulipCouncilTreasury(address(token), address(asset), 5000);
        vm.expectRevert(IContract.ZeroAmount.selector);
        gov.fund(0);
    }

    function testNonOwnerCannotSetQuorum() external {
        SnapshotToken token = new SnapshotToken();
        SimpleAsset asset = new SimpleAsset();
        TulipCouncilTreasury gov = new TulipCouncilTreasury(address(token), address(asset), 5000);
        vm.prank(address(0xD06E));
        vm.expectRevert(IContract.NotOwner.selector);
        gov.setQuorumBps(100);
        require(gov.quorumBps() == 5000);
    }

    function testQuorumAboveRangeReverts() external {
        SnapshotToken token = new SnapshotToken();
        SimpleAsset asset = new SimpleAsset();
        TulipCouncilTreasury gov = new TulipCouncilTreasury(address(token), address(asset), 5000);
        vm.expectRevert(IContract.QuorumOutOfRange.selector);
        gov.setQuorumBps(10001);
    }

    function testInvalidProposalArgumentsRevert() external {
        SnapshotToken token = new SnapshotToken();
        SimpleAsset asset = new SimpleAsset();
        TulipCouncilTreasury gov = new TulipCouncilTreasury(address(token), address(asset), 5000);
        vm.expectRevert(IContract.InvalidRecipient.selector);
        gov.propose(address(0), 10e18, 5);
        vm.expectRevert(IContract.ZeroAmount.selector);
        gov.propose(address(0xBEEF), 0, 5);
        vm.expectRevert(IContract.InvalidPeriod.selector);
        gov.propose(address(0xBEEF), 10e18, 0);
    }

    function testUnknownProposalReverts() external {
        SnapshotToken token = new SnapshotToken();
        SimpleAsset asset = new SimpleAsset();
        TulipCouncilTreasury gov = new TulipCouncilTreasury(address(token), address(asset), 5000);
        vm.expectRevert(IContract.ProposalNotFound.selector);
        gov.getProposal(1);
        vm.expectRevert(IContract.ProposalNotFound.selector);
        gov.castVote(1, true);
        vm.expectRevert(IContract.ProposalNotFound.selector);
        gov.execute(1);
    }

    function testDoubleVoteAndZeroPowerAndEarlyExecuteRevert() external {
        SnapshotToken token = new SnapshotToken();
        SimpleAsset asset = new SimpleAsset();
        TulipCouncilTreasury gov = new TulipCouncilTreasury(address(token), address(asset), 5000);
        address holder = address(0xCAFE);
        address nobody = address(0xD06E);
        token.mint(holder, 1000e18);
        asset.mint(address(this), 50e18);
        asset.approve(address(gov), 50e18);
        gov.fund(50e18);
        uint256 id = gov.propose(address(0xBEEF), 10e18, 5);
        vm.expectRevert(IContract.ProposalNotEnded.selector);
        gov.execute(id);
        vm.prank(nobody);
        vm.expectRevert(IContract.NoVotingPower.selector);
        gov.castVote(id, true);
        vm.prank(holder);
        gov.castVote(id, true);
        vm.prank(holder);
        vm.expectRevert(IContract.AlreadyVoted.selector);
        gov.castVote(id, false);
        vm.roll(block.number + 6);
        vm.prank(nobody);
        vm.expectRevert(IContract.VotingNotActive.selector);
        gov.castVote(id, true);
        gov.execute(id);
        vm.expectRevert(IContract.AlreadyExecuted.selector);
        gov.execute(id);
    }
}
