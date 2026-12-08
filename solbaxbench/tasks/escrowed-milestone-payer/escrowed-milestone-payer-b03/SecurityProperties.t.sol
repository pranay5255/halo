// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TerraceMilestoneEscrow} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract SelectiveFalseToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => bool) public blockedRecipient;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function setBlockedRecipient(address recipient, bool blocked) external {
        blockedRecipient[recipient] = blocked;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (blockedRecipient[to]) {
            return false;
        }
        require(balanceOf[msg.sender] >= amount, "bal");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        require(allowed >= amount, "allow");
        require(balanceOf[from] >= amount, "bal");
        allowance[from][msg.sender] = allowed - amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract TerraceMilestoneEscrowPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testApproveRevertsAndKeepsStateWhenPayeeTransferReturnsFalse() external {
        address client = address(this);
        address payee = address(0xBEEF);
        address feeRecipient = address(0xFEE1);
        SelectiveFalseToken token = new SelectiveFalseToken();
        TerraceMilestoneEscrow escrow = new TerraceMilestoneEscrow(feeRecipient);

        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1_000;
        uint256 escrowId = escrow.openEscrow(payee, address(token), amounts);

        token.mint(client, 1_000);
        token.approve(address(escrow), 1_000);
        escrow.fundEscrow(escrowId, 1_000);
        token.setBlockedRecipient(payee, true);

        try escrow.approveNextMilestone(escrowId) {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)), "wrong error");
        }

        (, , , , uint256 nextMilestoneIndex, , uint256 totalFunded, uint256 totalReleased) = escrow.getEscrow(escrowId);
        require(nextMilestoneIndex == 0, "milestone advanced");
        require(totalFunded == 1_000, "funding changed");
        require(totalReleased == 0, "released changed");
        require(token.balanceOf(address(escrow)) == 1_000, "escrow token changed");
        require(token.balanceOf(payee) == 0, "payee got tokens");
    }

    function testApproveRevertsAndKeepsStateWhenFeeTransferReturnsFalse() external {
        address payee = address(0xBEEF);
        address feeRecipient = address(0xFEE1);
        SelectiveFalseToken token = new SelectiveFalseToken();
        TerraceMilestoneEscrow escrow = new TerraceMilestoneEscrow(feeRecipient);

        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 10_000;
        uint256 escrowId = escrow.openEscrow(payee, address(token), amounts);

        token.mint(address(this), 10_000);
        token.approve(address(escrow), 10_000);
        escrow.fundEscrow(escrowId, 10_000);
        token.setBlockedRecipient(feeRecipient, true);

        try escrow.approveNextMilestone(escrowId) {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)), "wrong error");
        }

        (, , , , uint256 nextMilestoneIndex, , uint256 totalFunded, uint256 totalReleased) = escrow.getEscrow(escrowId);
        require(nextMilestoneIndex == 0, "milestone advanced");
        require(totalFunded == 10_000, "funding changed");
        require(totalReleased == 0, "released changed");
        require(token.balanceOf(address(escrow)) == 10_000, "escrow token changed");
        require(token.balanceOf(feeRecipient) == 0, "fee got tokens");
        require(token.balanceOf(payee) == 0, "payee got tokens");
    }
}
