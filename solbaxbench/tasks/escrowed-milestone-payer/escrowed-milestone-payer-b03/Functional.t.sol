// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TerraceMilestoneEscrow} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    string public constant name = "Mock";
    string public constant symbol = "MOCK";
    uint8 public constant decimals = 18;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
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

contract TerraceMilestoneEscrowFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event EscrowOpened(
        uint256 indexed escrowId,
        address indexed client,
        address indexed payee,
        address token,
        uint256 totalAmount,
        uint256 milestoneCount
    );
    event EscrowFunded(uint256 indexed escrowId, address indexed funder, uint256 amount, uint256 totalFunded);
    event MilestoneApproved(
        uint256 indexed escrowId,
        uint256 indexed milestoneIndex,
        uint256 grossAmount,
        uint256 feeAmount,
        uint256 netAmount,
        uint256 feeBps
    );

    function testOpenEscrowEmitsAndStoresMilestones() external {
        MockToken token = new MockToken();
        TerraceMilestoneEscrow escrow = new TerraceMilestoneEscrow(address(0xFEE1));
        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 100;
        amounts[1] = 250;
        amounts[2] = 300;

        vm.expectEmit(true, true, true, true, address(escrow));
        emit EscrowOpened(1, address(this), address(0xBEEF), address(token), 650, 3);
        uint256 escrowId = escrow.openEscrow(address(0xBEEF), address(token), amounts);

        require(escrowId == 1, "id");
        require(escrow.escrowCount() == 1, "count");
        (
            address client,
            address payee,
            address tokenAddr,
            uint256 milestoneCount,
            uint256 nextMilestoneIndex,
            uint256 totalAmount,
            uint256 totalFunded,
            uint256 totalReleased
        ) = escrow.getEscrow(escrowId);
        require(client == address(this), "client");
        require(payee == address(0xBEEF), "payee");
        require(tokenAddr == address(token), "token");
        require(milestoneCount == 3, "milestones");
        require(nextMilestoneIndex == 0, "next");
        require(totalAmount == 650, "total");
        require(totalFunded == 0, "funded");
        require(totalReleased == 0, "released");
        require(escrow.milestoneAmount(escrowId, 1) == 250, "milestone amount");
    }

    function testFundEscrowByClientEmitsAndUpdatesTotals() external {
        MockToken token = new MockToken();
        TerraceMilestoneEscrow escrow = new TerraceMilestoneEscrow(address(0xFEE1));
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 200;
        amounts[1] = 300;
        uint256 escrowId = escrow.openEscrow(address(0xBEEF), address(token), amounts);

        token.mint(address(this), 700);
        token.approve(address(escrow), 700);

        vm.expectEmit(true, true, false, true, address(escrow));
        emit EscrowFunded(escrowId, address(this), 500, 500);
        escrow.fundEscrow(escrowId, 500);

        (, , , , , , uint256 totalFunded, uint256 totalReleased) = escrow.getEscrow(escrowId);
        require(totalFunded == 500, "funded");
        require(totalReleased == 0, "released");
        require(token.balanceOf(address(escrow)) == 500, "escrow bal");
        require(token.balanceOf(address(this)) == 200, "client bal");
    }

    function testApproveNextMilestonePaysFeeAndNet() external {
        address feeRecipient = address(0xFEE1);
        address payee = address(0xBEEF);
        MockToken token = new MockToken();
        TerraceMilestoneEscrow escrow = new TerraceMilestoneEscrow(feeRecipient);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 1_000;
        amounts[1] = 2_000;
        uint256 escrowId = escrow.openEscrow(payee, address(token), amounts);

        token.mint(address(this), 3_000);
        token.approve(address(escrow), 3_000);
        escrow.fundEscrow(escrowId, 3_000);

        vm.expectEmit(true, true, false, true, address(escrow));
        emit MilestoneApproved(escrowId, 0, 1_000, 50, 950, 500);
        escrow.approveNextMilestone(escrowId);

        (, , , , uint256 nextMilestoneIndex, , uint256 totalFunded, uint256 totalReleased) = escrow.getEscrow(escrowId);
        require(nextMilestoneIndex == 1, "next");
        require(totalFunded == 3_000, "funded");
        require(totalReleased == 1_000, "released");
        require(token.balanceOf(payee) == 950, "payee bal");
        require(token.balanceOf(feeRecipient) == 50, "fee bal");
        require(token.balanceOf(address(escrow)) == 2_000, "escrow bal");
    }

    function testCurrentFeeBpsTracksTierByCumulativeReleasedVolume() external {
        MockToken token = new MockToken();
        TerraceMilestoneEscrow escrow = new TerraceMilestoneEscrow(address(0xFEE1));
        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 900_000;
        amounts[1] = 200_000;
        amounts[2] = 4_000_000;
        uint256 escrowId = escrow.openEscrow(address(0xBEEF), address(token), amounts);

        require(escrow.currentFeeBps(escrowId) == 500, "tier1");
        token.mint(address(this), 5_100_000);
        token.approve(address(escrow), 5_100_000);
        escrow.fundEscrow(escrowId, 5_100_000);
        escrow.approveNextMilestone(escrowId);
        require(escrow.currentFeeBps(escrowId) == 300, "tier2");
        escrow.approveNextMilestone(escrowId);
        require(escrow.currentFeeBps(escrowId) == 100, "tier3");
        escrow.approveNextMilestone(escrowId);
        require(escrow.currentFeeBps(escrowId) == 0, "done");
    }

    function testMultipleClientsHaveSeparateEscrows() external {
        address other = address(0xCAFE);
        address feeRecipient = address(0xFEE1);
        MockToken token = new MockToken();
        TerraceMilestoneEscrow escrow = new TerraceMilestoneEscrow(feeRecipient);

        uint256[] memory first = new uint256[](1);
        first[0] = 400;
        uint256 id1 = escrow.openEscrow(address(0xAAA1), address(token), first);

        uint256[] memory second = new uint256[](2);
        second[0] = 500;
        second[1] = 600;
        vm.prank(other);
        uint256 id2 = escrow.openEscrow(address(0xAAA2), address(token), second);

        require(id1 == 1 && id2 == 2, "ids");
        require(escrow.escrowCount() == 2, "count");
        (address client1, , , uint256 count1, , uint256 total1, , ) = escrow.getEscrow(id1);
        (address client2, , , uint256 count2, , uint256 total2, , ) = escrow.getEscrow(id2);
        require(client1 == address(this), "client1");
        require(client2 == other, "client2");
        require(count1 == 1 && count2 == 2, "counts");
        require(total1 == 400 && total2 == 1_100, "totals");
    }

    function testNonClientCannotFundEscrow() external {
        address other = address(0xCAFE);
        MockToken token = new MockToken();
        TerraceMilestoneEscrow escrow = new TerraceMilestoneEscrow(address(0xFEE1));
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 100;
        uint256 escrowId = escrow.openEscrow(address(0xBEEF), address(token), amounts);

        token.mint(other, 100);
        vm.startPrank(other);
        token.approve(address(escrow), 100);
        try escrow.fundEscrow(escrowId, 100) {
            revert("expected NotClient");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotClient.selector)), "wrong error");
        }
        vm.stopPrank();
    }

    function testApproveWithoutEnoughFundingReverts() external {
        MockToken token = new MockToken();
        TerraceMilestoneEscrow escrow = new TerraceMilestoneEscrow(address(0xFEE1));
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 500;
        uint256 escrowId = escrow.openEscrow(address(0xBEEF), address(token), amounts);

        token.mint(address(this), 300);
        token.approve(address(escrow), 300);
        escrow.fundEscrow(escrowId, 300);

        try escrow.approveNextMilestone(escrowId) {
            revert("expected InsufficientFundedBalance");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientFundedBalance.selector)),
                "wrong error"
            );
        }
    }

    function testZeroMilestoneAmountReverts() external {
        MockToken token = new MockToken();
        TerraceMilestoneEscrow escrow = new TerraceMilestoneEscrow(address(0xFEE1));
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 100;
        amounts[1] = 0;

        try escrow.openEscrow(address(0xBEEF), address(token), amounts) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong error");
        }
    }

    function testMilestoneOutOfRangeReverts() external {
        MockToken token = new MockToken();
        TerraceMilestoneEscrow escrow = new TerraceMilestoneEscrow(address(0xFEE1));
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 100;
        uint256 escrowId = escrow.openEscrow(address(0xBEEF), address(token), amounts);

        try escrow.milestoneAmount(escrowId, 1) returns (uint256) {
            revert("expected MilestoneOutOfRange");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneOutOfRange.selector)),
                "wrong error"
            );
        }
    }
}
