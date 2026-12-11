// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RavineMarginDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockCollateralToken {
    string public name = "Mock Collateral";
    string public symbol = "MCOL";
    uint8 public decimals = 18;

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

contract RavineMarginDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event CollateralDeposited(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount);
    event Repaid(address indexed account, uint256 amount);
    event Liquidated(address indexed liquidator, address indexed account, uint256 repaidDebt, uint256 seizedCollateral, uint256 bonusBps, uint256 newCumulativeVolume);
    event PriceUpdated(uint256 newPriceBps);

    function testDepositCollateralEmitsAndTracksPosition() external {
        MockCollateralToken token = new MockCollateralToken();
        RavineMarginDesk desk = new RavineMarginDesk(address(token), 20_000);

        token.mint(address(this), 500);
        token.approve(address(desk), 500);

        vm.expectEmit(true, false, false, true, address(desk));
        emit CollateralDeposited(address(this), 200);
        desk.depositCollateral(200);

        (uint256 collateral, uint256 debt) = desk.positionOf(address(this));
        require(collateral == 200, "collateral");
        require(debt == 0, "debt");
        require(token.balanceOf(address(desk)) == 200, "desk token bal");
        require(desk.collateralToken() == address(token), "token addr");
        require(desk.owner() == address(this), "owner");
        require(desk.collateralPriceBps() == 20_000, "price");
    }

    function testBorrowRepayAndWithdrawFlow() external {
        MockCollateralToken token = new MockCollateralToken();
        RavineMarginDesk desk = new RavineMarginDesk(address(token), 20_000);

        token.mint(address(this), 1_000);
        token.approve(address(desk), 1_000);

        desk.depositCollateral(150);

        vm.expectEmit(true, false, false, true, address(desk));
        emit Borrowed(address(this), 100);
        desk.borrow(100);

        vm.expectEmit(true, false, false, true, address(desk));
        emit Repaid(address(this), 40);
        desk.repay(40);

        vm.expectEmit(true, false, false, true, address(desk));
        emit CollateralWithdrawn(address(this), 30);
        desk.withdrawCollateral(30);

        (uint256 collateral, uint256 debt) = desk.positionOf(address(this));
        require(collateral == 120, "final collateral");
        require(debt == 60, "final debt");
        require(token.balanceOf(address(this)) == 840, "user bal");
        require(token.balanceOf(address(desk)) == 160, "desk bal");
    }

    function testMultipleActorsPositionsRemainSeparate() external {
        MockCollateralToken token = new MockCollateralToken();
        RavineMarginDesk desk = new RavineMarginDesk(address(token), 20_000);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        token.mint(alice, 500);
        token.mint(bob, 500);

        vm.startPrank(alice);
        token.approve(address(desk), 500);
        desk.depositCollateral(120);
        desk.borrow(80);
        vm.stopPrank();

        vm.startPrank(bob);
        token.approve(address(desk), 500);
        desk.depositCollateral(200);
        desk.borrow(100);
        vm.stopPrank();

        (uint256 aliceCol, uint256 aliceDebt) = desk.positionOf(alice);
        (uint256 bobCol, uint256 bobDebt) = desk.positionOf(bob);
        require(aliceCol == 120 && aliceDebt == 80, "alice pos");
        require(bobCol == 200 && bobDebt == 100, "bob pos");
        require(desk.cumulativeLiquidated(alice) == 0, "alice volume");
        require(desk.cumulativeLiquidated(bob) == 0, "bob volume");
    }

    function testOwnerCanUpdatePriceAndNonOwnerCannot() external {
        MockCollateralToken token = new MockCollateralToken();
        RavineMarginDesk desk = new RavineMarginDesk(address(token), 20_000);
        address outsider = address(0xCAFE);

        vm.expectEmit(false, false, false, true, address(desk));
        emit PriceUpdated(17_500);
        desk.setCollateralPriceBps(17_500);
        require(desk.collateralPriceBps() == 17_500, "updated price");

        vm.prank(outsider);
        try desk.setCollateralPriceBps(15_000) {
            revert("expected Unauthorized");
        } catch (bytes memory reason) {
            _assertCustomError(reason, IContract.Unauthorized.selector);
        }
    }

    function testWithdrawThatBreaksRatioReverts() external {
        MockCollateralToken token = new MockCollateralToken();
        RavineMarginDesk desk = new RavineMarginDesk(address(token), 20_000);

        token.mint(address(this), 500);
        token.approve(address(desk), 500);
        desk.depositCollateral(150);
        desk.borrow(100);

        try desk.withdrawCollateral(80) {
            revert("expected DebtTooHigh");
        } catch (bytes memory reason) {
            _assertCustomError(reason, IContract.DebtTooHigh.selector);
        }

        (uint256 collateral, uint256 debt) = desk.positionOf(address(this));
        require(collateral == 150 && debt == 100, "position changed");
    }

    function testLiquidationUsesTierOneBonusAndUpdatesVolume() external {
        MockCollateralToken token = new MockCollateralToken();
        RavineMarginDesk desk = new RavineMarginDesk(address(token), 20_000);
        address borrower = address(0xBEEF);
        address liquidator = address(0xF00D);

        token.mint(borrower, 100);
        token.mint(liquidator, 500);

        vm.startPrank(borrower);
        token.approve(address(desk), 100);
        desk.depositCollateral(100);
        desk.borrow(130);
        vm.stopPrank();

        desk.setCollateralPriceBps(14_000);
        require(desk.quoteLiquidationBonusBps(liquidator) == 1_200, "tier one");

        vm.startPrank(liquidator);
        token.approve(address(desk), 500);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Liquidated(liquidator, borrower, 50, 40, 1_200, 50);
        desk.liquidate(borrower, 50);
        vm.stopPrank();

        (uint256 collateral, uint256 debt) = desk.positionOf(borrower);
        require(collateral == 60, "borrower collateral");
        require(debt == 80, "borrower debt");
        require(desk.cumulativeLiquidated(liquidator) == 50, "volume");
        require(token.balanceOf(liquidator) == 490, "liquidator balance");
    }

    function testZeroDepositAndRepayAboveDebtRevert() external {
        MockCollateralToken token = new MockCollateralToken();
        RavineMarginDesk desk = new RavineMarginDesk(address(token), 20_000);

        token.mint(address(this), 500);
        token.approve(address(desk), 500);

        try desk.depositCollateral(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _assertCustomError(reason, IContract.ZeroAmount.selector);
        }

        desk.depositCollateral(150);
        desk.borrow(50);

        try desk.repay(60) {
            revert("expected RepayExceedsDebt");
        } catch (bytes memory reason2) {
            _assertCustomError(reason2, IContract.RepayExceedsDebt.selector);
        }
    }

    function testHealthyPositionCannotBeLiquidated() external {
        MockCollateralToken token = new MockCollateralToken();
        RavineMarginDesk desk = new RavineMarginDesk(address(token), 20_000);
        address borrower = address(0xABCD);
        address liquidator = address(0xDCBA);

        token.mint(borrower, 200);
        token.mint(liquidator, 200);

        vm.startPrank(borrower);
        token.approve(address(desk), 200);
        desk.depositCollateral(100);
        desk.borrow(100);
        vm.stopPrank();

        vm.startPrank(liquidator);
        token.approve(address(desk), 200);
        try desk.liquidate(borrower, 10) {
            revert("expected PositionHealthy");
        } catch (bytes memory reason) {
            _assertCustomError(reason, IContract.PositionHealthy.selector);
        }
        vm.stopPrank();
    }

    function _assertCustomError(bytes memory reason, bytes4 selector) private pure {
        require(keccak256(reason) == keccak256(abi.encodeWithSelector(selector)), "wrong error");
    }
}
