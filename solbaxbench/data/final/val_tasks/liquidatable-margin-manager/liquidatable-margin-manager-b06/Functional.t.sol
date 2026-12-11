// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RimeMarginNetting} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;
    bool public failTransfer;
    bool public failTransferFrom;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function setFailTransfer(bool value) external {
        failTransfer = value;
    }

    function setFailTransferFrom(bool value) external {
        failTransferFrom = value;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfer) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransferFrom) return false;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MockPriceOracle {
    uint80 public roundId;
    int256 public answer;
    uint256 public startedAt;
    uint256 public updatedAt;
    uint80 public answeredInRound;

    constructor(int256 answer_, uint256 updatedAt_) {
        roundId = 1;
        answer = answer_;
        startedAt = updatedAt_;
        updatedAt = updatedAt_;
        answeredInRound = 1;
    }

    function setRoundData(
        uint80 roundId_,
        int256 answer_,
        uint256 startedAt_,
        uint256 updatedAt_,
        uint80 answeredInRound_
    ) external {
        roundId = roundId_;
        answer = answer_;
        startedAt = startedAt_;
        updatedAt = updatedAt_;
        answeredInRound = answeredInRound_;
    }

    function latestRoundData()
        external
        view
        returns (uint80, int256, uint256, uint256, uint80)
    {
        return (roundId, answer, startedAt, updatedAt, answeredInRound);
    }
}

contract RimeMarginNettingFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event CollateralPosted(address indexed account, uint256 amount);
    event DebtDrawn(address indexed account, uint256 amount);
    event DebtRepaid(address indexed account, uint256 amount);
    event CollateralPulled(address indexed account, uint256 amount);
    event PositionSettled(
        address indexed account,
        address indexed payer,
        address indexed collateralRecipient,
        uint256 repaidDebt,
        uint256 seizedCollateral
    );

    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant LIQUIDATOR = address(0xCAFE);
    address private constant TREASURY = address(0xD00D);

    function _deploy() internal returns (RimeMarginNetting manager, MockERC20 collateral, MockERC20 debt, MockPriceOracle oracle) {
        collateral = new MockERC20();
        debt = new MockERC20();
        oracle = new MockPriceOracle(2e8, block.timestamp);
        manager = new RimeMarginNetting(address(collateral), address(debt), address(oracle));

        collateral.mint(address(this), 1_000_000);
        collateral.mint(ALICE, 1_000_000);
        collateral.mint(BOB, 1_000_000);
        debt.mint(address(manager), 1_000_000);
        debt.mint(address(this), 1_000_000);
        debt.mint(LIQUIDATOR, 1_000_000);
    }

    function testPostCollateralEmitsAndCreditsBalance() external {
        (RimeMarginNetting manager, MockERC20 collateral, , ) = _deploy();

        vm.expectEmit(true, false, false, true, address(manager));
        emit CollateralPosted(address(this), 100);
        manager.postCollateral(100);

        require(manager.collateralOf(address(this)) == 100, "collateral not recorded");
        require(collateral.balanceOf(address(manager)) == 100, "collateral not pulled");
        require(collateral.balanceOf(address(this)) == 1_000_000 - 100, "sender balance not reduced");
    }

    function testDrawDebtEmitsAndTransfersDebtToken() external {
        (RimeMarginNetting manager, , MockERC20 debt, ) = _deploy();
        manager.postCollateral(100);

        vm.expectEmit(true, false, false, true, address(manager));
        emit DebtDrawn(address(this), 100);
        manager.drawDebt(100);

        require(manager.debtOf(address(this)) == 100, "debt not recorded");
        require(debt.balanceOf(address(this)) == 1_000_000 + 100, "debt tokens not received");
    }

    function testRepayDebtEmitsAndReducesDebt() external {
        (RimeMarginNetting manager, , , ) = _deploy();
        manager.postCollateral(100);
        manager.drawDebt(100);

        vm.expectEmit(true, false, false, true, address(manager));
        emit DebtRepaid(address(this), 40);
        manager.repayDebt(40);

        require(manager.debtOf(address(this)) == 60, "debt not reduced");
    }

    function testPullCollateralRequiresMarginAndEmits() external {
        (RimeMarginNetting manager, MockERC20 collateral, , ) = _deploy();
        manager.postCollateral(100);
        manager.drawDebt(100);

        vm.expectEmit(true, false, false, true, address(manager));
        emit CollateralPulled(address(this), 20);
        manager.pullCollateral(20);

        require(manager.collateralOf(address(this)) == 80, "remaining collateral wrong");
        require(collateral.balanceOf(address(this)) == 1_000_000 - 100 + 20, "collateral token not returned");
    }

    function testBatchSettleProcessesSeveralEntriesAndEmits() external {
        (RimeMarginNetting manager, MockERC20 collateral, MockERC20 debt, MockPriceOracle oracle) = _deploy();

        vm.startPrank(ALICE);
        manager.postCollateral(100);
        manager.drawDebt(100);
        vm.stopPrank();

        vm.startPrank(BOB);
        manager.postCollateral(200);
        manager.drawDebt(200);
        vm.stopPrank();

        oracle.setRoundData(2, 1e8, block.timestamp, block.timestamp, 2);

        address[] memory accounts = new address[](2);
        accounts[0] = ALICE;
        accounts[1] = BOB;
        uint256[] memory repayAmounts = new uint256[](2);
        repayAmounts[0] = 50;
        repayAmounts[1] = 100;

        vm.expectEmit(true, true, true, true, address(manager));
        emit PositionSettled(ALICE, LIQUIDATOR, TREASURY, 50, 53);
        vm.expectEmit(true, true, true, true, address(manager));
        emit PositionSettled(BOB, LIQUIDATOR, TREASURY, 100, 105);
        vm.prank(LIQUIDATOR);
        manager.batchSettle(accounts, repayAmounts, TREASURY);

        require(manager.debtOf(ALICE) == 50, "alice debt wrong");
        require(manager.collateralOf(ALICE) == 47, "alice collateral wrong");
        require(manager.debtOf(BOB) == 100, "bob debt wrong");
        require(manager.collateralOf(BOB) == 95, "bob collateral wrong");
        require(collateral.balanceOf(TREASURY) == 158, "recipient collateral wrong");
        require(debt.balanceOf(LIQUIDATOR) == 1_000_000 - 150, "liquidator debt token wrong");
    }

    function testBatchSettleRevertsOnLengthMismatch() external {
        (RimeMarginNetting manager, , , ) = _deploy();
        address[] memory accounts = new address[](2);
        accounts[0] = ALICE;
        accounts[1] = BOB;
        uint256[] memory repayAmounts = new uint256[](1);
        repayAmounts[0] = 1;

        try manager.batchSettle(accounts, repayAmounts, TREASURY) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)),
                "wrong error"
            );
        }
    }

    function testDrawDebtRevertsOnInvalidPrice() external {
        (RimeMarginNetting manager, , , MockPriceOracle oracle) = _deploy();
        manager.postCollateral(100);
        oracle.setRoundData(2, 0, block.timestamp, block.timestamp, 2);

        try manager.drawDebt(1) {
            revert("expected InvalidPrice");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidPrice.selector)),
                "wrong error"
            );
        }
    }

    function testPullCollateralRevertsWhenAmountExceedsPosted() external {
        (RimeMarginNetting manager, , , ) = _deploy();
        manager.postCollateral(10);

        try manager.pullCollateral(11) {
            revert("expected InsufficientCollateralBalance");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateralBalance.selector)),
                "wrong error"
            );
        }
    }

    function testRepayDebtRevertsOnExcessiveRepayment() external {
        (RimeMarginNetting manager, , , ) = _deploy();
        manager.postCollateral(100);
        manager.drawDebt(50);

        try manager.repayDebt(51) {
            revert("expected ExcessiveRepayment");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExcessiveRepayment.selector)),
                "wrong error"
            );
        }
    }

    function testBatchSettleRevertsWhenPositionStillSafe() external {
        (RimeMarginNetting manager, , , ) = _deploy();
        vm.startPrank(ALICE);
        manager.postCollateral(100);
        manager.drawDebt(100);
        vm.stopPrank();

        address[] memory accounts = new address[](1);
        accounts[0] = ALICE;
        uint256[] memory repayAmounts = new uint256[](1);
        repayAmounts[0] = 10;

        try manager.batchSettle(accounts, repayAmounts, TREASURY) {
            revert("expected PositionStillSafe");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PositionStillSafe.selector)),
                "wrong error"
            );
        }
    }
}
