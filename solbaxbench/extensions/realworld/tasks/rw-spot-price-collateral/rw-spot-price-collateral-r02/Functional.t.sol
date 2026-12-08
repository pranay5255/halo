// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FennelSpotDesk} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function prank(address sender) external;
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

contract MockPoolFeed {
    uint256 public reserveCollateral;
    uint256 public reserveQuote;

    constructor(uint256 c, uint256 q) {
        reserveCollateral = c;
        reserveQuote = q;
    }

    function setReserves(uint256 c, uint256 q) external {
        reserveCollateral = c;
        reserveQuote = q;
    }

    function getReserves() external view returns (uint256, uint256) {
        return (reserveCollateral, reserveQuote);
    }

    function latestPrice() external view returns (uint256 price, uint256 updatedAt) {
        if (reserveCollateral == 0 || reserveQuote == 0) return (0, block.timestamp);
        return (reserveQuote * 1e18 / reserveCollateral, block.timestamp);
    }
}

contract FennelSpotDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 amount);
    event BorrowRequested(address indexed account, uint256 amount, uint256 price, uint256 requestedAt);
    event BorrowExecuted(address indexed account, uint256 amount, uint256 price);
    event Repaid(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);
    event RequestCancelled(address indexed account);

    function _desk() internal returns (FennelSpotDesk desk, MockERC20 token, MockPoolFeed feed) {
        token = new MockERC20();
        feed = new MockPoolFeed(1000, 1000);
        desk = new FennelSpotDesk(address(token), address(feed));
        token.mint(address(this), 1000);
        token.mint(address(desk), 1000);
    }

    function testDepositCreditsCollateralAndPullsTokens() external {
        (FennelSpotDesk desk, MockERC20 token, ) = _desk();
        vm.expectEmit(true, false, false, true, address(desk));
        emit Deposited(address(this), 100);
        desk.deposit(100);
        require(desk.collateralOf(address(this)) == 100);
        require(token.balanceOf(address(desk)) == 1100);
        require(token.balanceOf(address(this)) == 900);
    }

    function testRequestBorrowRecordsPendingState() external {
        (FennelSpotDesk desk, , ) = _desk();
        desk.deposit(100);
        vm.expectEmit(true, false, false, false, address(desk));
        emit BorrowRequested(address(this), 50, 1e18, block.timestamp);
        desk.requestBorrow(50);
        require(desk.pendingAmount(address(this)) == 50);
        require(desk.pendingPrice(address(this)) == 1e18);
        require(desk.pendingAt(address(this)) == block.timestamp);
    }

    function testExecuteBorrowHappyPathSendsTokens() external {
        (FennelSpotDesk desk, MockERC20 token, ) = _desk();
        desk.deposit(100);
        desk.requestBorrow(50);
        vm.expectEmit(true, false, false, false, address(desk));
        emit BorrowExecuted(address(this), 50, 1e18);
        desk.executeBorrow();
        require(desk.debtOf(address(this)) == 50);
        require(desk.pendingAmount(address(this)) == 0);
        require(desk.pendingPrice(address(this)) == 0);
        require(desk.pendingAt(address(this)) == 0);
        require(token.balanceOf(address(this)) == 950);
    }

    function testCancelRequestClearsPending() external {
        (FennelSpotDesk desk, , ) = _desk();
        desk.deposit(100);
        desk.requestBorrow(50);
        vm.expectEmit(true, false, false, false, address(desk));
        emit RequestCancelled(address(this));
        desk.cancelRequest();
        require(desk.pendingAmount(address(this)) == 0);
        try desk.executeBorrow() { revert("expected NoPendingRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingRequest.selector)));
        }
    }

    function testRepayReducesDebt() external {
        (FennelSpotDesk desk, , ) = _desk();
        desk.deposit(100);
        desk.requestBorrow(50);
        desk.executeBorrow();
        vm.expectEmit(true, false, false, true, address(desk));
        emit Repaid(address(this), 20);
        desk.repay(20);
        require(desk.debtOf(address(this)) == 30);
    }

    function testWithdrawCollateralReturnsTokens() external {
        (FennelSpotDesk desk, MockERC20 token, ) = _desk();
        desk.deposit(100);
        vm.expectEmit(true, false, false, true, address(desk));
        emit CollateralWithdrawn(address(this), 40);
        desk.withdrawCollateral(40);
        require(desk.collateralOf(address(this)) == 60);
        require(token.balanceOf(address(this)) == 940);
        require(token.balanceOf(address(desk)) == 1060);
    }

    function testMultipleActorsHaveSeparateState() external {
        (FennelSpotDesk desk, MockERC20 token, ) = _desk();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        token.mint(alice, 200);
        token.mint(bob, 200);
        vm.prank(alice);
        desk.deposit(120);
        vm.prank(bob);
        desk.deposit(80);
        vm.prank(alice);
        desk.requestBorrow(60);
        vm.prank(alice);
        desk.executeBorrow();
        require(desk.collateralOf(alice) == 120);
        require(desk.debtOf(alice) == 60);
        require(desk.collateralOf(bob) == 80);
        require(desk.debtOf(bob) == 0);
        require(desk.pendingAmount(bob) == 0);
    }

    function testZeroAmountsRevert() external {
        (FennelSpotDesk desk, , ) = _desk();
        try desk.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        try desk.requestBorrow(0) { revert("expected ZeroAmount"); }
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

    function testDuplicateRequestReverts() external {
        (FennelSpotDesk desk, , ) = _desk();
        desk.deposit(100);
        desk.requestBorrow(50);
        try desk.requestBorrow(10) { revert("expected PendingRequestExists"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PendingRequestExists.selector)));
        }
        require(desk.pendingAmount(address(this)) == 50);
    }

    function testExecuteWithoutRequestReverts() external {
        (FennelSpotDesk desk, , ) = _desk();
        try desk.executeBorrow() { revert("expected NoPendingRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingRequest.selector)));
        }
    }

    function testExecuteAboveLimitReverts() external {
        (FennelSpotDesk desk, , ) = _desk();
        desk.deposit(100);
        desk.requestBorrow(81);
        try desk.executeBorrow() { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(desk.debtOf(address(this)) == 0);
    }

    function testRepayAboveDebtReverts() external {
        (FennelSpotDesk desk, , ) = _desk();
        desk.deposit(100);
        desk.requestBorrow(50);
        desk.executeBorrow();
        try desk.repay(51) { revert("expected ExcessiveRepayment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExcessiveRepayment.selector)));
        }
        require(desk.debtOf(address(this)) == 50);
    }

    function testZeroReservesRevert() external {
        MockERC20 token = new MockERC20();
        MockPoolFeed feed = new MockPoolFeed(0, 0);
        FennelSpotDesk desk = new FennelSpotDesk(address(token), address(feed));
        token.mint(address(this), 100);
        desk.deposit(100);
        try desk.requestBorrow(1) { revert("expected InvalidReserves"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidReserves.selector)));
        }
    }

    function testWithdrawCollateralBlockedByDebt() external {
        (FennelSpotDesk desk, , ) = _desk();
        desk.deposit(100);
        desk.requestBorrow(80);
        desk.executeBorrow();
        try desk.withdrawCollateral(1) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(desk.collateralOf(address(this)) == 100);
        desk.repay(10);
        desk.withdrawCollateral(1);
        require(desk.collateralOf(address(this)) == 99);
    }
}
