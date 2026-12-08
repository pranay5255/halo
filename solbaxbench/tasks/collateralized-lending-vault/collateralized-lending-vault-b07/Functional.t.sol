// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CovenantVault} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function prank(address who) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MockPriceFeed {
    int256 public answer;
    uint256 public updatedAt;

    constructor(int256 answer_, uint256 updatedAt_) {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function set(int256 answer_, uint256 updatedAt_) external {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, answer, updatedAt, updatedAt, 1);
    }
}

contract CovenantVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant RECORDER = address(0xA11CE);
    address private constant OTHER = address(0xB0B);

    event Deposited(address indexed account, uint256 amount);
    event MilestoneRecorded(uint256 indexed milestoneId);
    event Borrowed(address indexed account, uint256 indexed milestoneId, uint256 amount);
    event Repaid(address indexed account, uint256 amount);

    function _vault() internal returns (CovenantVault vault, MockERC20 token, MockPriceFeed feed) {
        token = new MockERC20();
        feed = new MockPriceFeed(1e18, block.timestamp);
        vault = new CovenantVault(address(token), address(feed), RECORDER);
        token.mint(address(this), 1000);
        token.mint(OTHER, 1000);
        token.mint(address(vault), 1000);
    }

    function testDepositCreditsCollateralAndPullsTokens() external {
        (CovenantVault vault, MockERC20 token, ) = _vault();
        vm.expectEmit(true, false, false, true, address(vault));
        emit Deposited(address(this), 100);
        vault.deposit(100);
        require(vault.collateralOf(address(this)) == 100);
        require(token.balanceOf(address(vault)) == 1100);
        require(token.balanceOf(address(this)) == 900);
    }

    function testRecordMilestoneByRecorderEmitsAndSetsFlag() external {
        (CovenantVault vault, , ) = _vault();
        require(!vault.milestoneMet(7));
        vm.prank(RECORDER);
        vm.expectEmit(false, true, false, false, address(vault));
        emit MilestoneRecorded(7);
        vault.recordMilestone(7);
        require(vault.milestoneMet(7));
    }

    function testRecordMilestoneFromOtherCallerReverts() external {
        (CovenantVault vault, , ) = _vault();
        vm.prank(OTHER);
        try vault.recordMilestone(7) { revert("expected Unauthorized"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Unauthorized.selector)));
        }
        require(!vault.milestoneMet(7));
    }

    function testRecordMilestoneTwiceReverts() external {
        (CovenantVault vault, , ) = _vault();
        vm.prank(RECORDER);
        vault.recordMilestone(7);
        vm.prank(RECORDER);
        try vault.recordMilestone(7) { revert("expected MilestoneAlreadyRecorded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneAlreadyRecorded.selector)));
        }
    }

    function testBorrowWithoutMilestoneReverts() external {
        (CovenantVault vault, , ) = _vault();
        vault.deposit(100);
        try vault.borrow(7, 10) { revert("expected MilestoneNotMet"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.MilestoneNotMet.selector)));
        }
        require(vault.debtOf(address(this)) == 0);
    }

    function testBorrowAfterMilestoneSendsTokens() external {
        (CovenantVault vault, MockERC20 token, ) = _vault();
        vault.deposit(100);
        vm.prank(RECORDER);
        vault.recordMilestone(7);
        vm.expectEmit(true, true, false, true, address(vault));
        emit Borrowed(address(this), 7, 50);
        vault.borrow(7, 50);
        require(vault.debtOf(address(this)) == 50);
        require(token.balanceOf(address(this)) == 950);
    }

    function testBorrowAboveLimitReverts() external {
        (CovenantVault vault, , ) = _vault();
        vault.deposit(100);
        vm.prank(RECORDER);
        vault.recordMilestone(7);
        try vault.borrow(7, 76) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(vault.debtOf(address(this)) == 0);
    }

    function testMultipleActorsTrackSeparately() external {
        (CovenantVault vault, MockERC20 token, ) = _vault();
        vault.deposit(100);
        vm.prank(OTHER);
        vault.deposit(40);
        vm.prank(RECORDER);
        vault.recordMilestone(9);
        vm.prank(OTHER);
        vault.borrow(9, 30);
        require(vault.collateralOf(address(this)) == 100);
        require(vault.collateralOf(OTHER) == 40);
        require(vault.debtOf(address(this)) == 0);
        require(vault.debtOf(OTHER) == 30);
        require(token.balanceOf(OTHER) == 990);
    }

    function testRepayReducesDebtAndEmits() external {
        (CovenantVault vault, , ) = _vault();
        vault.deposit(100);
        vm.prank(RECORDER);
        vault.recordMilestone(7);
        vault.borrow(7, 50);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Repaid(address(this), 20);
        vault.repay(20);
        require(vault.debtOf(address(this)) == 30);
    }

    function testZeroDepositReverts() external {
        (CovenantVault vault, , ) = _vault();
        try vault.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testZeroBorrowReverts() external {
        (CovenantVault vault, , ) = _vault();
        vault.deposit(100);
        vm.prank(RECORDER);
        vault.recordMilestone(7);
        try vault.borrow(7, 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testNonPositivePriceReverts() external {
        (CovenantVault vault, , MockPriceFeed feed) = _vault();
        vault.deposit(100);
        vm.prank(RECORDER);
        vault.recordMilestone(7);
        feed.set(0, block.timestamp);
        try vault.borrow(7, 1) { revert("expected InvalidPrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidPrice.selector)));
        }
    }

    function testRepayAboveDebtReverts() external {
        (CovenantVault vault, , ) = _vault();
        vault.deposit(100);
        vm.prank(RECORDER);
        vault.recordMilestone(7);
        vault.borrow(7, 50);
        try vault.repay(51) { revert("expected ExcessiveRepayment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExcessiveRepayment.selector)));
        }
        require(vault.debtOf(address(this)) == 50);
    }
}
