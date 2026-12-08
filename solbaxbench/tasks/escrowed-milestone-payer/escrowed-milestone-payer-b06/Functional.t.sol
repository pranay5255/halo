// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CascadeMilestoneEscrow} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    mapping(address => uint256) private _balances;
    mapping(address => mapping(address => uint256)) private _allowances;

    function mint(address to, uint256 amount) external {
        _balances[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        _allowances[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(_balances[msg.sender] >= amount, "bal");
        _balances[msg.sender] -= amount;
        _balances[to] += amount;
        return true;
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

contract CascadeMilestoneEscrowFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event PlanCreated(
        uint256 indexed planId,
        address indexed payer,
        address indexed worker,
        address token,
        uint256 milestoneCount,
        uint256 totalAmount
    );
    event MilestoneAccepted(uint256 indexed planId, uint256 indexed milestoneId, uint256 amount);
    event BatchPaid(uint256 indexed planId, uint256 count, uint256 totalAmount);

    function testCreatePlanStoresDataAndEmits() external {
        CascadeMilestoneEscrow escrow = new CascadeMilestoneEscrow();
        MockToken token = new MockToken();
        address worker = address(0xBEEF);

        token.mint(address(this), 1000);
        token.approve(address(escrow), 1000);

        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 100;
        amounts[1] = 200;
        amounts[2] = 300;

        vm.expectEmit(true, true, true, true, address(escrow));
        emit PlanCreated(1, address(this), worker, address(token), 3, 600);
        uint256 planId = escrow.createPlan(address(token), worker, amounts);

        require(planId == 1, "plan id");
        require(escrow.planPayer(planId) == address(this), "payer");
        require(escrow.planWorker(planId) == worker, "worker");
        require(escrow.planToken(planId) == address(token), "token");
        require(escrow.milestoneCount(planId) == 3, "count");
        require(escrow.milestoneAmount(planId, 0) == 100, "m0");
        require(escrow.milestoneAmount(planId, 1) == 200, "m1");
        require(escrow.milestoneAmount(planId, 2) == 300, "m2");
        require(escrow.escrowedBalance(planId) == 600, "escrowed");
        require(escrow.nextPlanId() == 2, "next");
        require(token.balanceOf(address(escrow)) == 600, "funded");
    }

    function testAcceptBatchPaysWorkerAndMarksReleased() external {
        CascadeMilestoneEscrow escrow = new CascadeMilestoneEscrow();
        MockToken token = new MockToken();
        address worker = address(0xCAFE);

        token.mint(address(this), 1000);
        token.approve(address(escrow), 1000);

        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 100;
        amounts[1] = 200;
        amounts[2] = 300;
        uint256 planId = escrow.createPlan(address(token), worker, amounts);

        uint256[] memory milestoneIds = new uint256[](2);
        milestoneIds[0] = 0;
        milestoneIds[1] = 2;

        vm.expectEmit(true, true, false, true, address(escrow));
        emit MilestoneAccepted(planId, 0, 100);
        vm.expectEmit(true, true, false, true, address(escrow));
        emit MilestoneAccepted(planId, 2, 300);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit BatchPaid(planId, 2, 400);
        escrow.acceptMilestones(planId, milestoneIds);

        require(escrow.milestoneReleased(planId, 0), "released0");
        require(!escrow.milestoneReleased(planId, 1), "released1");
        require(escrow.milestoneReleased(planId, 2), "released2");
        require(escrow.escrowedBalance(planId) == 200, "remaining");
        require(token.balanceOf(worker) == 400, "worker paid");
        require(token.balanceOf(address(escrow)) == 200, "contract balance");
    }

    function testDifferentPayersHaveIndependentPlans() external {
        CascadeMilestoneEscrow escrow = new CascadeMilestoneEscrow();
        MockToken token = new MockToken();
        address payerTwo = address(0xABCD);
        address workerOne = address(0x1111);
        address workerTwo = address(0x2222);

        token.mint(address(this), 500);
        token.mint(payerTwo, 700);

        token.approve(address(escrow), 500);
        uint256[] memory first = new uint256[](2);
        first[0] = 100;
        first[1] = 150;
        uint256 planOne = escrow.createPlan(address(token), workerOne, first);

        vm.prank(payerTwo);
        token.approve(address(escrow), 700);
        uint256[] memory second = new uint256[](2);
        second[0] = 250;
        second[1] = 300;
        vm.prank(payerTwo);
        uint256 planTwo = escrow.createPlan(address(token), workerTwo, second);

        require(planOne == 1 && planTwo == 2, "ids");
        require(escrow.planPayer(planOne) == address(this), "payer one");
        require(escrow.planPayer(planTwo) == payerTwo, "payer two");
        require(escrow.planWorker(planOne) == workerOne, "worker one");
        require(escrow.planWorker(planTwo) == workerTwo, "worker two");
        require(escrow.escrowedBalance(planOne) == 250, "escrow one");
        require(escrow.escrowedBalance(planTwo) == 550, "escrow two");
    }

    function testOnlyPayerCanAcceptMilestones() external {
        CascadeMilestoneEscrow escrow = new CascadeMilestoneEscrow();
        MockToken token = new MockToken();
        address worker = address(0xAAAA);
        address stranger = address(0xBBBB);

        token.mint(address(this), 300);
        token.approve(address(escrow), 300);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 100;
        amounts[1] = 200;
        uint256 planId = escrow.createPlan(address(token), worker, amounts);

        uint256[] memory milestoneIds = new uint256[](1);
        milestoneIds[0] = 0;

        vm.prank(stranger);
        try escrow.acceptMilestones(planId, milestoneIds) {
            revert("expected NotPlanPayer");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotPlanPayer.selector)), "wrong error");
        }

        require(!escrow.milestoneReleased(planId, 0), "state changed");
        require(escrow.escrowedBalance(planId) == 300, "escrow changed");
    }

    function testCreatePlanRejectsEmptyMilestones() external {
        CascadeMilestoneEscrow escrow = new CascadeMilestoneEscrow();
        MockToken token = new MockToken();

        uint256[] memory amounts = new uint256[](0);
        try escrow.createPlan(address(token), address(0x1234), amounts) returns (uint256) {
            revert("expected EmptyMilestoneSet");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EmptyMilestoneSet.selector)), "wrong error");
        }

        require(escrow.nextPlanId() == 1, "advanced");
    }

    function testCreatePlanRejectsZeroAddress() external {
        CascadeMilestoneEscrow escrow = new CascadeMilestoneEscrow();
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 50;

        try escrow.createPlan(address(0), address(0x1234), amounts) returns (uint256) {
            revert("expected ZeroAddress token");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)), "wrong error token");
        }

        MockToken token = new MockToken();
        try escrow.createPlan(address(token), address(0), amounts) returns (uint256) {
            revert("expected ZeroAddress worker");
        } catch (bytes memory reasonTwo) {
            require(keccak256(reasonTwo) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)), "wrong error worker");
        }
    }

    function testCreatePlanRejectsZeroMilestoneAmount() external {
        CascadeMilestoneEscrow escrow = new CascadeMilestoneEscrow();
        MockToken token = new MockToken();

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 10;
        amounts[1] = 0;

        try escrow.createPlan(address(token), address(0x1234), amounts) returns (uint256) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong error");
        }
    }

    function testAcceptRejectsInvalidMilestone() external {
        CascadeMilestoneEscrow escrow = new CascadeMilestoneEscrow();
        MockToken token = new MockToken();
        address worker = address(0x9999);

        token.mint(address(this), 200);
        token.approve(address(escrow), 200);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 50;
        amounts[1] = 150;
        uint256 planId = escrow.createPlan(address(token), worker, amounts);

        uint256[] memory milestoneIds = new uint256[](1);
        milestoneIds[0] = 2;

        try escrow.acceptMilestones(planId, milestoneIds) {
            revert("expected InvalidMilestone");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidMilestone.selector)), "wrong error");
        }

        require(escrow.escrowedBalance(planId) == 200, "escrow changed");
        require(token.balanceOf(worker) == 0, "worker paid");
    }

    function testAcceptRejectsAlreadyReleasedMilestone() external {
        CascadeMilestoneEscrow escrow = new CascadeMilestoneEscrow();
        MockToken token = new MockToken();
        address worker = address(0x7777);

        token.mint(address(this), 200);
        token.approve(address(escrow), 200);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 80;
        amounts[1] = 120;
        uint256 planId = escrow.createPlan(address(token), worker, amounts);

        uint256[] memory firstBatch = new uint256[](1);
        firstBatch[0] = 1;
        escrow.acceptMilestones(planId, firstBatch);

        try escrow.acceptMilestones(planId, firstBatch) {
            revert("expected MilestoneAlreadyReleased");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneAlreadyReleased.selector)), "wrong error");
        }

        require(escrow.escrowedBalance(planId) == 80, "escrow changed wrongly");
        require(token.balanceOf(worker) == 120, "worker balance");
    }
}
