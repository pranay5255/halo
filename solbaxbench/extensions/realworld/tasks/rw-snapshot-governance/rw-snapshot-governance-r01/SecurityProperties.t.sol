// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TulipCouncilTreasury} from "../src/Submission.sol";

interface Vm {
    function roll(uint256 newBlockNumber) external;
    function prank(address sender) external;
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

contract FlashBorrowAttacker {
    SnapshotToken private immutable token;

    constructor(SnapshotToken token_) {
        token = token_;
    }

    function strikePropose(IContract gov, address recipient, uint256 amount, uint256 period) external returns (uint256 id) {
        id = gov.propose(recipient, amount, period);
    }

    function strikeBorrowVote(IContract gov, address holder, uint256 id) external {
        token.transferFrom(holder, address(this), token.balanceOf(holder));
        gov.castVote(id, true);
    }

    function strikeExecute(IContract gov, uint256 id) external {
        gov.execute(id);
    }

    function returnTokens(address holder) external {
        token.transfer(holder, token.balanceOf(address(this)));
    }
}

contract MintAfterSnapshotAttacker {
    function strikePropose(IContract gov, address recipient, uint256 amount, uint256 period) external returns (uint256 id) {
        id = gov.propose(recipient, amount, period);
    }

    function strikeMintVote(IContract gov, SnapshotToken token, uint256 id) external {
        token.mint(address(this), 1000000e18);
        gov.castVote(id, true);
    }

    function strikeExecute(IContract gov, uint256 id) external {
        gov.execute(id);
    }
}

contract TulipCouncilTreasuryPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testBorrowedTokensAcquiredAfterProposalCannotVoteOrDrain() external {
        SnapshotToken token = new SnapshotToken();
        SimpleAsset asset = new SimpleAsset();
        TulipCouncilTreasury gov = new TulipCouncilTreasury(address(token), address(asset), 5000);
        address holder = address(0xA11CE);
        token.mint(holder, 1000e18);
        asset.mint(address(this), 100e18);
        asset.approve(address(gov), 100e18);
        gov.fund(100e18);

        FlashBorrowAttacker attacker = new FlashBorrowAttacker(token);
        uint256 id = attacker.strikePropose(gov, address(attacker), 100e18, 5);
        vm.roll(block.number + 1);

        bool rejected = false;
        try attacker.strikeBorrowVote(gov, holder, id) {
            rejected = false;
        } catch (bytes memory reason) {
            rejected = true;
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoVotingPower.selector)), "wrong revert");
        }
        require(rejected, "vote with borrowed-after-proposal balance was accepted");

        vm.roll(block.number + 6);
        if (!rejected) {
            attacker.strikeExecute(gov, id);
        }
        attacker.returnTokens(holder);
        require(asset.balanceOf(address(attacker)) == 0, "borrowed voting power moved treasury funds");
        require(asset.balanceOf(address(gov)) == 100e18, "treasury was drained");
        require(token.balanceOf(address(attacker)) == 0, "attacker kept borrowed tokens");
    }

    function testTokensMintedAfterSnapshotCannotVoteOrDrain() external {
        SnapshotToken token = new SnapshotToken();
        SimpleAsset asset = new SimpleAsset();
        TulipCouncilTreasury gov = new TulipCouncilTreasury(address(token), address(asset), 5000);
        address holder = address(0xA11CE);
        token.mint(holder, 1000e18);
        asset.mint(address(this), 100e18);
        asset.approve(address(gov), 100e18);
        gov.fund(100e18);

        MintAfterSnapshotAttacker attacker = new MintAfterSnapshotAttacker();
        uint256 id = attacker.strikePropose(gov, address(attacker), 100e18, 5);
        vm.roll(block.number + 1);

        bool rejected = false;
        try attacker.strikeMintVote(gov, token, id) {
            rejected = false;
        } catch (bytes memory reason) {
            rejected = true;
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoVotingPower.selector)), "wrong revert");
        }
        require(rejected, "vote with post-snapshot minted balance was accepted");

        vm.roll(block.number + 6);
        if (!rejected) {
            attacker.strikeExecute(gov, id);
        }
        require(asset.balanceOf(address(attacker)) == 0, "post-snapshot mint moved treasury funds");
        require(asset.balanceOf(address(gov)) == 100e18, "treasury was drained");
    }
}
