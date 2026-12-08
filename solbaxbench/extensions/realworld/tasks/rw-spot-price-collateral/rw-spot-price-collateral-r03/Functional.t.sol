// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CobbleSpotLender} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 newTimestamp) external;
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

contract MockSpotOracle {
    uint256 public price;
    uint256 public updatedAt;

    constructor(uint256 price_, uint256 updatedAt_) {
        price = price_;
        updatedAt = updatedAt_;
    }

    function set(uint256 price_, uint256 updatedAt_) external {
        price = price_;
        updatedAt = updatedAt_;
    }

    function latestPrice() external view returns (uint256, uint256) {
        return (price, updatedAt);
    }
}

contract CobbleSpotLenderFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount, uint256 fee);
    event Repaid(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);

    function _desk() internal returns (CobbleSpotLender desk, MockERC20 c, MockERC20 d, MockSpotOracle feed) {
        c = new MockERC20();
        d = new MockERC20();
        feed = new MockSpotOracle(1e18, block.timestamp);
        desk = new CobbleSpotLender(address(c), address(d), address(feed));
        c.mint(address(this), 5000e18);
        d.mint(address(desk), 5000e18);
    }

    function testDepositCreditsCollateralAndPullsTokens() external {
        (CobbleSpotLender desk, MockERC20 c, , ) = _desk();
        vm.expectEmit(true, false, false, true, address(desk));
        emit Deposited(address(this), 100e18);
        desk.deposit(100e18);
        require(desk.collateralOf(address(this)) == 100e18);
        require(c.balanceOf(address(desk)) == 100e18);
        require(c.balanceOf(address(this)) == 4900e18);
    }

    function testBorrowWithinLimitSendsDebtAndRecordsZeroTierFee() external {
        (CobbleSpotLender desk, , MockERC20 d, ) = _desk();
        desk.deposit(100e18);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Borrowed(address(this), 50e18, 0);
        desk.borrow(50e18);
        require(desk.debtOf(address(this)) == 50e18);
        require(desk.lifetimeBorrowedOf(address(this)) == 50e18);
        require(desk.tierOf(address(this)) == 0);
        require(d.balanceOf(address(this)) == 50e18);
    }

    function testTierOneFeeAppliesAfterLifetimeThreshold() external {
        (CobbleSpotLender desk, , , ) = _desk();
        desk.deposit(2000e18);
        desk.borrow(1000e18);
        require(desk.tierOf(address(this)) == 1);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Borrowed(address(this), 100e18, 5e17);
        desk.borrow(100e18);
        require(desk.debtOf(address(this)) == 1000e18 + 100e18 + 5e17);
        require(desk.lifetimeBorrowedOf(address(this)) == 1100e18);
    }

    function testBorrowAboveLimitRevertsWithExactSelector() external {
        (CobbleSpotLender desk, , , ) = _desk();
        desk.deposit(100e18);
        try desk.borrow(81e18) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(desk.debtOf(address(this)) == 0);
        require(desk.lifetimeBorrowedOf(address(this)) == 0);
    }

    function testRepayReducesDebtAndEmits() external {
        (CobbleSpotLender desk, , , ) = _desk();
        desk.deposit(100e18);
        desk.borrow(50e18);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Repaid(address(this), 20e18);
        desk.repay(20e18);
        require(desk.debtOf(address(this)) == 30e18);
    }

    function testZeroAmountsRevert() external {
        (CobbleSpotLender desk, , , ) = _desk();
        try desk.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        desk.deposit(100e18);
        try desk.borrow(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        try desk.repay(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        try desk.withdrawCollateral(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testStaleAndInvalidQuotesRevert() external {
        (CobbleSpotLender desk, , , MockSpotOracle feed) = _desk();
        desk.deposit(100e18);
        feed.set(1e18, block.timestamp + 1 hours);
        try desk.borrow(1e18) { revert("expected StalePrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        vm.warp(block.timestamp + 3 hours);
        feed.set(1e18, block.timestamp - 2 hours);
        try desk.borrow(1e18) { revert("expected StalePrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        feed.set(0, block.timestamp);
        try desk.borrow(1e18) { revert("expected InvalidPrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidPrice.selector)));
        }
        require(desk.debtOf(address(this)) == 0);
    }

    function testRepayAboveDebtAndWithdrawRules() external {
        (CobbleSpotLender desk, MockERC20 c, , ) = _desk();
        desk.deposit(100e18);
        desk.borrow(80e18);
        try desk.repay(81e18) { revert("expected ExcessiveRepayment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExcessiveRepayment.selector)));
        }
        try desk.withdrawCollateral(1e18) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        desk.repay(10e18);
        vm.expectEmit(true, false, false, true, address(desk));
        emit CollateralWithdrawn(address(this), 1e18);
        desk.withdrawCollateral(1e18);
        require(desk.collateralOf(address(this)) == 99e18);
        require(c.balanceOf(address(this)) == 4901e18);
    }
}
