// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PecanBatchLendingVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    string public name;
    string public symbol;
    uint8 public decimals = 18;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    constructor(string memory name_, string memory symbol_) {
        name = name_;
        symbol = symbol_;
    }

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

contract PecanBatchLendingVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event PositionOpened(address indexed owner, uint256 indexed positionId, uint256 collateralAmount, uint256 debtAmount);
    event BatchRepaid(address indexed owner, uint256 totalRepaid, uint256 collateralReleased);

    uint256 private constant WAD = 1e18;

    function _deploy() private returns (PecanBatchLendingVault vault, MockToken collateral, MockToken debt) {
        collateral = new MockToken("Collateral", "COL");
        debt = new MockToken("Debt", "DEBT");
        vault = new PecanBatchLendingVault(address(collateral), address(debt), 2e18);
        debt.mint(address(vault), 1_000_000e18);
    }

    function testOpenPositionTransfersAssetsAndEmits() external {
        (PecanBatchLendingVault vault, MockToken collateral, MockToken debt) = _deploy();
        collateral.mint(address(this), 10e18);
        collateral.approve(address(vault), type(uint256).max);

        vm.expectEmit(true, true, false, true, address(vault));
        emit PositionOpened(address(this), 1, 5e18, 8e18);
        uint256 id = vault.openPosition(5e18, 8e18);

        require(id == 1, "id");
        (address owner, uint256 collateralAmount, uint256 debtAmount) = vault.positionState(1);
        require(owner == address(this), "owner");
        require(collateralAmount == 5e18, "collateral");
        require(debtAmount == 8e18, "debt");
        require(collateral.balanceOf(address(vault)) == 5e18, "vault col");
        require(debt.balanceOf(address(this)) == 8e18, "user debt");
        require(vault.totalOpenDebt() == 8e18, "open debt");
        require(vault.nextPositionId() == 2, "next id");
    }

    function testBatchRepayAcrossTwoPositionsReleasesCollateralAndEmits() external {
        (PecanBatchLendingVault vault, MockToken collateral, MockToken debt) = _deploy();
        collateral.mint(address(this), 20e18);
        collateral.approve(address(vault), type(uint256).max);

        vault.openPosition(6e18, 6e18);
        vault.openPosition(8e18, 8e18);

        debt.approve(address(vault), type(uint256).max);

        uint256[] memory ids = new uint256[](2);
        uint256[] memory repays = new uint256[](2);
        ids[0] = 1;
        ids[1] = 2;
        repays[0] = 3e18;
        repays[1] = 8e18;

        vm.expectEmit(true, false, false, true, address(vault));
        emit BatchRepaid(address(this), 11e18, 11e18);
        vault.batchRepay(ids, repays);

        (, uint256 col1, uint256 debt1) = vault.positionState(1);
        (, uint256 col2, uint256 debt2) = vault.positionState(2);
        require(col1 == 3e18 && debt1 == 3e18, "pos1");
        require(col2 == 0 && debt2 == 0, "pos2");
        require(collateral.balanceOf(address(this)) == 17e18, "returned collateral");
        require(vault.totalOpenDebt() == 3e18, "remaining debt");
    }

    function testSecondUserPositionsAreIndependent() external {
        (PecanBatchLendingVault vault, MockToken collateral, ) = _deploy();
        address other = address(0xBEEF);

        collateral.mint(address(this), 10e18);
        collateral.mint(other, 10e18);

        collateral.approve(address(vault), type(uint256).max);
        vault.openPosition(4e18, 5e18);

        vm.startPrank(other);
        collateral.approve(address(vault), type(uint256).max);
        vault.openPosition(7e18, 10e18);
        vm.stopPrank();

        (address owner1, uint256 col1, uint256 debt1) = vault.positionState(1);
        (address owner2, uint256 col2, uint256 debt2) = vault.positionState(2);
        require(owner1 == address(this) && col1 == 4e18 && debt1 == 5e18, "first state");
        require(owner2 == other && col2 == 7e18 && debt2 == 10e18, "second state");
        require(vault.totalOpenDebt() == 15e18, "total debt");
    }

    function testOpenPositionAboveLimitReverts() external {
        (PecanBatchLendingVault vault, MockToken collateral, ) = _deploy();
        collateral.mint(address(this), 5e18);
        collateral.approve(address(vault), type(uint256).max);

        try vault.openPosition(5e18, 11e18) {
            revert("expected ExceedsMaxBorrow");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExceedsMaxBorrow.selector)), "wrong revert");
        }
    }

    function testBatchRepayLengthMismatchReverts() external {
        (PecanBatchLendingVault vault, MockToken collateral, ) = _deploy();
        collateral.mint(address(this), 5e18);
        collateral.approve(address(vault), type(uint256).max);
        vault.openPosition(5e18, 5e18);

        uint256[] memory ids = new uint256[](1);
        uint256[] memory repays = new uint256[](2);
        ids[0] = 1;
        repays[0] = 1e18;
        repays[1] = 1e18;

        try vault.batchRepay(ids, repays) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)), "wrong revert");
        }
    }

    function testBatchRepayByNonOwnerReverts() external {
        (PecanBatchLendingVault vault, MockToken collateral, MockToken debt) = _deploy();
        address other = address(0xCAFE);
        collateral.mint(address(this), 5e18);
        collateral.approve(address(vault), type(uint256).max);
        vault.openPosition(5e18, 5e18);

        debt.mint(other, 2e18);
        vm.startPrank(other);
        debt.approve(address(vault), type(uint256).max);
        uint256[] memory ids = new uint256[](1);
        uint256[] memory repays = new uint256[](1);
        ids[0] = 1;
        repays[0] = 1e18;
        try vault.batchRepay(ids, repays) {
            revert("expected NotPositionOwner");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotPositionOwner.selector)), "wrong revert");
        }
        vm.stopPrank();
    }

    function testBatchRepayZeroEntryReverts() external {
        (PecanBatchLendingVault vault, MockToken collateral, MockToken debt) = _deploy();
        collateral.mint(address(this), 5e18);
        collateral.approve(address(vault), type(uint256).max);
        vault.openPosition(5e18, 5e18);
        debt.approve(address(vault), type(uint256).max);

        uint256[] memory ids = new uint256[](1);
        uint256[] memory repays = new uint256[](1);
        ids[0] = 1;
        repays[0] = 0;

        try vault.batchRepay(ids, repays) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong revert");
        }
    }

    function testBatchRepayAboveDebtReverts() external {
        (PecanBatchLendingVault vault, MockToken collateral, MockToken debt) = _deploy();
        collateral.mint(address(this), 5e18);
        collateral.approve(address(vault), type(uint256).max);
        vault.openPosition(5e18, 5e18);
        debt.approve(address(vault), type(uint256).max);

        uint256[] memory ids = new uint256[](1);
        uint256[] memory repays = new uint256[](1);
        ids[0] = 1;
        repays[0] = 6e18;

        try vault.batchRepay(ids, repays) {
            revert("expected RepayExceedsDebt");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RepayExceedsDebt.selector)), "wrong revert");
        }
    }

    function testViewFunctionsReportConfiguration() external {
        (PecanBatchLendingVault vault, MockToken collateral, MockToken debt) = _deploy();
        require(vault.collateralToken() == address(collateral), "collateral token");
        require(vault.debtToken() == address(debt), "debt token");
        require(vault.maxLoanPerCollateralWad() == 2e18, "ratio");
        require(vault.maxBorrowable(7e18) == 14e18, "max borrowable");
        require(vault.nextPositionId() == 1, "initial next id");
        require(vault.totalOpenDebt() == 0, "initial debt");
        require(WAD == 1e18, "wad");
    }
}
