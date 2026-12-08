// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {OnyxInterestSharePool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalSupply;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract OnyxInterestSharePoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event OperatorSet(address indexed previousOperator, address indexed newOperator);
    event InterestAccrued(address indexed operator, uint256 amount, uint256 totalAssets);
    event Deposit(address indexed account, uint256 assets, uint256 shares);
    event Withdraw(address indexed account, uint256 shares, uint256 assets);
    event Borrow(address indexed account, uint256 assets, uint256 debtShares);
    event Repay(address indexed account, uint256 debtShares, uint256 assets);

    function _deploy() internal returns (MockToken, OnyxInterestSharePool) {
        MockToken token = new MockToken();
        return (token, new OnyxInterestSharePool(IERC20(address(token))));
    }

    function testConstructorRejectsZeroAsset() external {
        try new OnyxInterestSharePool(IERC20(address(0))) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
    }

    function testAdminSetsOperatorAndEmits() external {
        (, OnyxInterestSharePool pool) = _deploy();
        address op = address(0x0FE2);
        vm.expectEmit(true, true, false, false, address(pool));
        emit OperatorSet(address(0), op);
        pool.setOperator(op);
        require(pool.operator() == op);
        require(pool.admin() == address(this));
    }

    function testSetOperatorZeroAddressReverts() external {
        (, OnyxInterestSharePool pool) = _deploy();
        try pool.setOperator(address(0)) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
    }

    function testNonAdminCannotSetOperator() external {
        (, OnyxInterestSharePool pool) = _deploy();
        vm.prank(address(0xBAD));
        try pool.setOperator(address(0x0FE2)) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        require(pool.operator() == address(0));
    }

    function testOperatorAccruesInterestAndEmits() external {
        (, OnyxInterestSharePool pool) = _deploy();
        address op = address(0x0FE2);
        pool.setOperator(op);
        vm.expectEmit(true, false, false, true, address(pool));
        emit InterestAccrued(op, 500, 500);
        vm.prank(op);
        pool.accrueInterest(500);
        require(pool.totalAssets() == 500);
    }

    function testNonOperatorCannotAccrue() external {
        (, OnyxInterestSharePool pool) = _deploy();
        pool.setOperator(address(0x0FE2));
        vm.prank(address(0xBAD));
        try pool.accrueInterest(1) { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }
        require(pool.totalAssets() == 0);
    }

    function testAccrueZeroReverts() external {
        (, OnyxInterestSharePool pool) = _deploy();
        address op = address(0x0FE2);
        pool.setOperator(op);
        vm.prank(op);
        try pool.accrueInterest(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testFirstDepositMintsSharesOneToOneAndEmits() external {
        (MockToken token, OnyxInterestSharePool pool) = _deploy();
        token.mint(address(this), 1000);
        token.approve(address(pool), 1000);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Deposit(address(this), 400, 400);
        uint256 shares = pool.deposit(400);
        require(shares == 400);
        require(pool.balanceOf(address(this)) == 400);
        require(pool.totalShares() == 400);
        require(pool.totalAssets() == 400);
        require(token.balanceOf(address(pool)) == 400);
        require(token.balanceOf(address(this)) == 600);
    }

    function testDepositAfterInterestMintsProportionally() external {
        (MockToken token, OnyxInterestSharePool pool) = _deploy();
        address op = address(0x0FE2);
        address whale = address(0xA11CE);
        pool.setOperator(op);
        token.mint(whale, 1000);
        vm.prank(whale);
        token.approve(address(pool), 1000);
        vm.prank(whale);
        pool.deposit(1000);
        vm.prank(op);
        pool.accrueInterest(1000);
        token.mint(address(this), 500);
        token.approve(address(pool), 500);
        uint256 shares = pool.deposit(500);
        require(shares == 250);
        require(pool.totalShares() == 1250);
        require(pool.totalAssets() == 2500);
        require(pool.balanceOf(address(this)) == 250);
    }

    function testWithdrawReturnsAssetsAndEmits() external {
        (MockToken token, OnyxInterestSharePool pool) = _deploy();
        address op = address(0x0FE2);
        pool.setOperator(op);
        token.mint(address(this), 1000);
        token.approve(address(pool), 1000);
        pool.deposit(1000);
        vm.prank(op);
        pool.accrueInterest(1000);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Withdraw(address(this), 500, 1000);
        uint256 assets = pool.withdraw(500);
        require(assets == 1000);
        require(pool.balanceOf(address(this)) == 500);
        require(pool.totalShares() == 500);
        require(pool.totalAssets() == 1000);
        require(token.balanceOf(address(this)) == 1000);
    }

    function testBorrowAndRepayCycle() external {
        (MockToken token, OnyxInterestSharePool pool) = _deploy();
        address borrower = address(0xB0770);
        token.mint(address(this), 1000);
        token.approve(address(pool), 1000);
        pool.deposit(1000);
        token.mint(borrower, 500);
        vm.prank(borrower);
        token.approve(address(pool), 500);
        vm.prank(borrower);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Borrow(borrower, 400, 400);
        uint256 debtShares = pool.borrow(400);
        require(debtShares == 400);
        require(pool.debtSharesOf(borrower) == 400);
        require(pool.totalDebtShares() == 400);
        require(pool.totalDebtAssets() == 400);
        require(token.balanceOf(borrower) == 900);
        vm.prank(borrower);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Repay(borrower, 400, 400);
        uint256 assets = pool.repay(400);
        require(assets == 400);
        require(pool.debtSharesOf(borrower) == 0);
        require(pool.totalDebtShares() == 0);
        require(pool.totalDebtAssets() == 0);
        require(token.balanceOf(borrower) == 500);
    }

    function testZeroDepositReverts() external {
        (, OnyxInterestSharePool pool) = _deploy();
        try pool.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(pool.totalShares() == 0);
    }

    function testWithdrawAboveSharesReverts() external {
        (MockToken token, OnyxInterestSharePool pool) = _deploy();
        token.mint(address(this), 100);
        token.approve(address(pool), 100);
        pool.deposit(100);
        try pool.withdraw(101) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        require(pool.balanceOf(address(this)) == 100);
    }

    function testBorrowAboveLiquidityReverts() external {
        (, OnyxInterestSharePool pool) = _deploy();
        try pool.borrow(1) { revert("expected InsufficientLiquidity"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientLiquidity.selector)));
        }
        require(pool.totalDebtShares() == 0);
    }

    function testRepayAboveDebtReverts() external {
        (MockToken token, OnyxInterestSharePool pool) = _deploy();
        address borrower = address(0xB0770);
        token.mint(address(this), 1000);
        token.approve(address(pool), 1000);
        pool.deposit(1000);
        token.mint(borrower, 100);
        vm.prank(borrower);
        token.approve(address(pool), 100);
        vm.prank(borrower);
        pool.borrow(100);
        vm.prank(borrower);
        try pool.repay(101) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        require(pool.debtSharesOf(borrower) == 100);
    }

    function testPreviewsMatchConversions() external {
        (MockToken token, OnyxInterestSharePool pool) = _deploy();
        address op = address(0x0FE2);
        pool.setOperator(op);
        token.mint(address(this), 1000);
        token.approve(address(pool), 1000);
        pool.deposit(1000);
        vm.prank(op);
        pool.accrueInterest(1000);
        require(pool.previewDeposit(500) == 250);
        require(pool.previewWithdraw(500) == 1000);
        require(pool.previewBorrow(300) == 300);
        require(pool.previewRepay(300) == 0);
        pool.borrow(300);
        require(pool.previewBorrow(150) == 150);
        require(pool.previewRepay(300) == 300);
    }
}
