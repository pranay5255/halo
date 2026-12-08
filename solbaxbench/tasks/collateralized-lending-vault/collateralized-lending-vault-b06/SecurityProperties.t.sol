// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {PecanBatchLendingVault} from "../src/Submission.sol";

interface Vm {
    function startPrank(address sender) external;
    function stopPrank() external;
}

contract MockToken {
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

contract PecanBatchLendingVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _deploy() private returns (PecanBatchLendingVault vault, MockToken collateral, MockToken debt) {
        collateral = new MockToken();
        debt = new MockToken();
        vault = new PecanBatchLendingVault(address(collateral), address(debt), 2e18);
        debt.mint(address(vault), 1_000_000e18);
    }

    function testPartialRepayUsesFloorRoundingForReleasedCollateral() external {
        (PecanBatchLendingVault vault, MockToken collateral, MockToken debt) = _deploy();
        address borrower = address(0xA11CE);

        collateral.mint(borrower, 5);
        debt.mint(borrower, 2);

        vm.startPrank(borrower);
        collateral.approve(address(vault), type(uint256).max);
        debt.approve(address(vault), type(uint256).max);
        uint256 id = vault.openPosition(5, 4);

        uint256[] memory ids = new uint256[](1);
        uint256[] memory repays = new uint256[](1);
        ids[0] = id;
        repays[0] = 2;

        vault.batchRepay(ids, repays);
        vm.stopPrank();

        (, uint256 collateralLeft, uint256 debtLeft) = vault.positionState(id);
        require(debtLeft == 2, "debt mismatch");
        require(collateralLeft == 3, "released collateral must round down");
    }

    function testBatchRepayCannotReleaseMoreThanFloorProportionAcrossEntries() external {
        (PecanBatchLendingVault vault, MockToken collateral, MockToken debt) = _deploy();
        address borrower = address(0xB0B);

        collateral.mint(borrower, 13);
        debt.mint(borrower, 4);

        vm.startPrank(borrower);
        collateral.approve(address(vault), type(uint256).max);
        debt.approve(address(vault), type(uint256).max);
        uint256 id1 = vault.openPosition(5, 4);
        uint256 id2 = vault.openPosition(8, 6);

        uint256[] memory ids = new uint256[](2);
        uint256[] memory repays = new uint256[](2);
        ids[0] = id1;
        ids[1] = id2;
        repays[0] = 2;
        repays[1] = 2;

        vault.batchRepay(ids, repays);
        vm.stopPrank();

        (, uint256 collateralLeft1, uint256 debtLeft1) = vault.positionState(id1);
        (, uint256 collateralLeft2, uint256 debtLeft2) = vault.positionState(id2);
        require(debtLeft1 == 2 && collateralLeft1 == 3, "position one floor result");
        require(debtLeft2 == 4 && collateralLeft2 == 6, "position two floor result");
    }
}
