// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RimeMarginNetting} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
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

contract RimeMarginNettingPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant LIQUIDATOR = address(0xCAFE);
    address private constant RECEIVER = address(0xD00D);

    function _deploy() internal returns (RimeMarginNetting manager, MockERC20 collateral, MockERC20 debt, MockPriceOracle oracle) {
        collateral = new MockERC20();
        debt = new MockERC20();
        oracle = new MockPriceOracle(2e8, block.timestamp);
        manager = new RimeMarginNetting(address(collateral), address(debt), address(oracle));

        collateral.mint(address(this), 1_000_000);
        collateral.mint(ALICE, 1_000_000);
        collateral.mint(BOB, 1_000_000);
        debt.mint(address(manager), 1_000_000);
        debt.mint(LIQUIDATOR, 1_000_000);
        debt.mint(address(this), 1_000_000);
    }

    function testStaleQuoteBlocksNewDebtDrawing() external {
        (RimeMarginNetting manager, , , ) = _deploy();
        manager.postCollateral(100);
        manager.drawDebt(50);

        vm.warp(block.timestamp + manager.maxPriceAge() + 1);

        try manager.drawDebt(1) {
            revert("expected StalePrice");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)),
                "wrong error"
            );
        }

        require(manager.debtOf(address(this)) == 50, "stale quote changed debt");
    }

    function testStaleQuoteBlocksWholeBatchSettlement() external {
        (RimeMarginNetting manager, , , MockPriceOracle oracle) = _deploy();

        vm.startPrank(ALICE);
        manager.postCollateral(100);
        manager.drawDebt(100);
        vm.stopPrank();

        vm.startPrank(BOB);
        manager.postCollateral(200);
        manager.drawDebt(200);
        vm.stopPrank();

        oracle.setRoundData(2, 1e8, block.timestamp, block.timestamp, 2);
        vm.warp(block.timestamp + manager.maxPriceAge() + 1);

        address[] memory accounts = new address[](2);
        accounts[0] = ALICE;
        accounts[1] = BOB;
        uint256[] memory repayAmounts = new uint256[](2);
        repayAmounts[0] = 50;
        repayAmounts[1] = 100;

        vm.prank(LIQUIDATOR);
        try manager.batchSettle(accounts, repayAmounts, RECEIVER) {
            revert("expected StalePrice");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)),
                "wrong error"
            );
        }

        require(manager.debtOf(ALICE) == 100, "alice debt changed on stale quote");
        require(manager.debtOf(BOB) == 200, "bob debt changed on stale quote");
        require(manager.collateralOf(ALICE) == 100, "alice collateral changed on stale quote");
        require(manager.collateralOf(BOB) == 200, "bob collateral changed on stale quote");
    }
}
