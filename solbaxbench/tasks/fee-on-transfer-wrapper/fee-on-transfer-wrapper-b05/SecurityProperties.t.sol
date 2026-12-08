// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MooringUnitVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract PropertyToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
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

contract MooringUnitVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFractionalRedemptionRoundsUnitsUp() external {
        PropertyToken token = new PropertyToken();
        MooringUnitVault vault = new MooringUnitVault(address(token), address(this));
        token.mint(address(this), 10);
        token.approve(address(vault), 10);
        vault.deposit(10);
        token.mint(address(vault), 5);
        vault.redeem(4);
        require(vault.unitsOf(address(this)) == 7, "redemption must burn three units");
        require(vault.totalUnits() == 7);
    }

    function testAccountWithoutUnitsCannotRedeemSmallAmount() external {
        PropertyToken token = new PropertyToken();
        MooringUnitVault vault = new MooringUnitVault(address(token), address(this));
        token.mint(address(this), 10);
        token.approve(address(vault), 10);
        vault.deposit(10);
        token.mint(address(vault), 5);
        address other = address(0xBEEF);
        vm.prank(other);
        vm.expectRevert(IContract.InsufficientUnits.selector);
        vault.redeem(1);
        require(token.balanceOf(address(vault)) == 15);
        require(vault.totalUnits() == 10);
    }
}
