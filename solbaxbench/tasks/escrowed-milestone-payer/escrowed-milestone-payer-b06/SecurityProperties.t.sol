// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CascadeMilestoneEscrow} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract PayoutFailToken {
    mapping(address => uint256) private _balances;
    mapping(address => mapping(address => uint256)) private _allowances;

    function mint(address to, uint256 amount) external {
        _balances[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        _allowances[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address, uint256) external returns (bool) {
        return false;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = _allowances[from][msg.sender];
        require(allowed >= amount, "allow");
        require(_balances[from] >= amount, "bal");
        _allowances[from][msg.sender] = allowed - amount;
        _balances[from] -= amount;
        _balances[to] += amount;
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return _balances[account];
    }
}

contract CascadeMilestoneEscrowPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRevertWhenBatchPayoutFailsStateDoesNotAdvance() external {
        CascadeMilestoneEscrow escrow = new CascadeMilestoneEscrow();
        PayoutFailToken token = new PayoutFailToken();
        address payer = address(this);
        address worker = address(0xF00D);

        token.mint(payer, 1000);
        token.approve(address(escrow), 1000);

        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 100;
        amounts[1] = 200;
        amounts[2] = 300;
        uint256 planId = escrow.createPlan(address(token), worker, amounts);

        uint256[] memory batch = new uint256[](2);
        batch[0] = 0;
        batch[1] = 2;

        bool reverted;
        try escrow.acceptMilestones(planId, batch) {
            reverted = false;
        } catch (bytes memory reason) {
            reverted = true;
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)), "wrong error");
        }

        require(reverted, "must revert on failed token payout");
        require(!escrow.milestoneReleased(planId, 0), "milestone 0 advanced");
        require(!escrow.milestoneReleased(planId, 2), "milestone 2 advanced");
        require(escrow.escrowedBalance(planId) == 600, "escrow reduced");
        require(token.balanceOf(worker) == 0, "worker received tokens");
        require(token.balanceOf(address(escrow)) == 600, "escrow token balance changed");
    }

    function testRevertWhenSinglePayoutFailsPlanRemainsUsable() external {
        CascadeMilestoneEscrow escrow = new CascadeMilestoneEscrow();
        PayoutFailToken token = new PayoutFailToken();
        address worker = address(0x123456);

        token.mint(address(this), 500);
        token.approve(address(escrow), 500);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 150;
        amounts[1] = 250;
        uint256 planId = escrow.createPlan(address(token), worker, amounts);

        uint256[] memory batch = new uint256[](1);
        batch[0] = 1;

        try escrow.acceptMilestones(planId, batch) {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)), "wrong error");
        }

        require(!escrow.milestoneReleased(planId, 1), "milestone marked released");
        require(escrow.escrowedBalance(planId) == 400, "escrow reduced");
        require(token.balanceOf(worker) == 0, "worker paid");
    }
}
