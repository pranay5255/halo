// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LendingVault} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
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
    int256 public price;
    uint256 public updatedAt;

    constructor(int256 price_, uint256 updatedAt_) {
        price = price_;
        updatedAt = updatedAt_;
    }

    function set(int256 price_, uint256 updatedAt_) external {
        price = price_;
        updatedAt = updatedAt_;
    }

    function latestPrice() external view returns (int256, uint256) {
        return (price, updatedAt);
    }
}

contract LendingVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount);
    event Repaid(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);

    function _vault() internal returns (LendingVault vault, MockERC20 token, MockPriceFeed feed) {
        token = new MockERC20();
        feed = new MockPriceFeed(1e18, block.timestamp);
        vault = new LendingVault(address(token), address(feed));
        token.mint(address(this), 1000);
        token.mint(address(vault), 1000);
    }

    function testDepositCreditsCollateralAndPullsTokens() external {
        (LendingVault vault, MockERC20 token, ) = _vault();
        vm.expectEmit(true, false, false, true, address(vault));
        emit Deposited(address(this), 100);
        vault.deposit(100);
        require(vault.collateralOf(address(this)) == 100);
        require(token.balanceOf(address(vault)) == 1100);
        require(token.balanceOf(address(this)) == 900);
    }

    function testBorrowWithinLimitSendsTokens() external {
        (LendingVault vault, MockERC20 token, ) = _vault();
        vault.deposit(100);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Borrowed(address(this), 50);
        vault.borrow(50);
        require(vault.debtOf(address(this)) == 50);
        require(token.balanceOf(address(this)) == 950);
    }

    function testBorrowAboveLimitReverts() external {
        (LendingVault vault, , ) = _vault();
        vault.deposit(100);
        try vault.borrow(81) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(vault.debtOf(address(this)) == 0);
    }

    function testRepayReducesDebt() external {
        (LendingVault vault, , ) = _vault();
        vault.deposit(100);
        vault.borrow(50);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Repaid(address(this), 20);
        vault.repay(20);
        require(vault.debtOf(address(this)) == 30);
    }

    function testZeroDepositReverts() external {
        (LendingVault vault, , ) = _vault();
        try vault.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testZeroBorrowReverts() external {
        (LendingVault vault, , ) = _vault();
        vault.deposit(100);
        try vault.borrow(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testNonPositivePriceReverts() external {
        (LendingVault vault, , MockPriceFeed feed) = _vault();
        vault.deposit(100);
        feed.set(-5, block.timestamp);
        try vault.borrow(1) { revert("expected InvalidPrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidPrice.selector)));
        }
    }

    function testRepayAboveDebtReverts() external {
        (LendingVault vault, , ) = _vault();
        vault.deposit(100);
        vault.borrow(50);
        try vault.repay(51) { revert("expected ExcessiveRepayment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExcessiveRepayment.selector)));
        }
        require(vault.debtOf(address(this)) == 50);
    }

    function testWithdrawCollateralReturnsTokens() external {
        (LendingVault vault, MockERC20 token, ) = _vault();
        vault.deposit(100);
        vm.expectEmit(true, false, false, true, address(vault));
        emit CollateralWithdrawn(address(this), 40);
        vault.withdrawCollateral(40);
        require(vault.collateralOf(address(this)) == 60);
        require(token.balanceOf(address(this)) == 940);
        require(token.balanceOf(address(vault)) == 1060);
    }

    function testWithdrawCollateralBlockedByOutstandingDebt() external {
        (LendingVault vault, , ) = _vault();
        vault.deposit(100);
        vault.borrow(80);
        try vault.withdrawCollateral(1) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(vault.collateralOf(address(this)) == 100);
        vault.repay(10);
        vault.withdrawCollateral(1);
        require(vault.collateralOf(address(this)) == 99);
        try vault.withdrawCollateral(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }
}
