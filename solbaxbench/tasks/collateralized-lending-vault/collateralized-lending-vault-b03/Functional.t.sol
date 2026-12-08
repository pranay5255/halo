// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AmberLadderVault} from "../src/Submission.sol";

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

contract AmberLadderVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount, uint256 fee);
    event Repaid(address indexed account, uint256 amount);

    function _vault() internal returns (AmberLadderVault vault, MockERC20 token, MockPriceFeed feed) {
        token = new MockERC20();
        feed = new MockPriceFeed(1e18, block.timestamp);
        vault = new AmberLadderVault(address(token), address(feed));
        token.mint(address(this), 100000);
        token.mint(address(vault), 100000);
    }

    function testDepositCreditsCollateralAndPullsTokens() external {
        (AmberLadderVault vault, MockERC20 token, ) = _vault();
        vm.expectEmit(true, false, false, true, address(vault));
        emit Deposited(address(this), 1000);
        vault.deposit(1000);
        require(vault.collateralOf(address(this)) == 1000);
        require(token.balanceOf(address(vault)) == 101000);
        require(token.balanceOf(address(this)) == 99000);
    }

    function testBorrowTierOneChargesNoFee() external {
        (AmberLadderVault vault, MockERC20 token, ) = _vault();
        vault.deposit(1000);
        require(vault.feeBpsFor(address(this)) == 0);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Borrowed(address(this), 500, 0);
        vault.borrow(500);
        require(vault.debtOf(address(this)) == 500);
        require(token.balanceOf(address(this)) == 99500);
    }

    function testBorrowTierTwoChargesFiftyBps() external {
        (AmberLadderVault vault, , ) = _vault();
        vault.deposit(100000);
        vault.borrow(1000);
        require(vault.feeBpsFor(address(this)) == 50);
        uint256 debtBefore = vault.debtOf(address(this));
        vault.borrow(1000);
        require(vault.debtOf(address(this)) == debtBefore + 1000 + 5);
    }

    function testBorrowTierThreeChargesHundredBps() external {
        (AmberLadderVault vault, , ) = _vault();
        vault.deposit(100000);
        vault.borrow(10000);
        require(vault.feeBpsFor(address(this)) == 100);
        uint256 debtBefore = vault.debtOf(address(this));
        vault.borrow(1000);
        require(vault.debtOf(address(this)) == debtBefore + 1000 + 10);
    }

    function testMultipleActorsTrackedSeparately() external {
        (AmberLadderVault vault, MockERC20 token, ) = _vault();
        address other = address(0xB0B);
        token.mint(other, 5000);
        vault.deposit(1000);
        vm.prank(other);
        vault.deposit(2000);
        vm.prank(other);
        vault.borrow(100);
        require(vault.collateralOf(address(this)) == 1000);
        require(vault.collateralOf(other) == 2000);
        require(vault.debtOf(address(this)) == 0);
        require(vault.debtOf(other) == 100);
    }

    function testRepayReducesDebtAndEmits() external {
        (AmberLadderVault vault, , ) = _vault();
        vault.deposit(1000);
        vault.borrow(500);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Repaid(address(this), 200);
        vault.repay(200);
        require(vault.debtOf(address(this)) == 300);
    }

    function testZeroDepositReverts() external {
        (AmberLadderVault vault, , ) = _vault();
        try vault.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testZeroBorrowReverts() external {
        (AmberLadderVault vault, , ) = _vault();
        vault.deposit(1000);
        try vault.borrow(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testBorrowAboveLimitReverts() external {
        (AmberLadderVault vault, , ) = _vault();
        vault.deposit(1000);
        try vault.borrow(801) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(vault.debtOf(address(this)) == 0);
    }

    function testNonPositiveAnswerReverts() external {
        (AmberLadderVault vault, , MockPriceFeed feed) = _vault();
        vault.deposit(1000);
        feed.set(0, block.timestamp);
        try vault.borrow(1) { revert("expected InvalidPrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidPrice.selector)));
        }
    }

    function testRepayAboveDebtReverts() external {
        (AmberLadderVault vault, , ) = _vault();
        vault.deposit(1000);
        vault.borrow(500);
        try vault.repay(501) { revert("expected ExcessiveRepayment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExcessiveRepayment.selector)));
        }
        require(vault.debtOf(address(this)) == 500);
    }
}
