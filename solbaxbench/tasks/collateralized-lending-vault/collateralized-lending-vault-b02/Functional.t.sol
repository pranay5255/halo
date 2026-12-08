// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OpalReleaseVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool, bool, bool, bool, address) external;
}

contract OpalReleaseFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Funded(address indexed account, uint256 amount);
    event ReleaseRequested(address indexed account, uint256 amount, uint256 repayment);
    event ReleaseExecuted(address indexed account, uint256 amount, uint256 repayment);

    receive() external payable {}

    function testFundAndOpen() external {
        OpalReleaseVault vault = new OpalReleaseVault();
        vm.deal(address(this), 30);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Funded(address(this), 10);
        vault.fund{value: 10}();
        vault.open{value: 10}(4);
        (uint256 collateral, uint256 debt) = vault.position(address(this));
        require(collateral == 10 && debt == 4);
        require(vault.liquidity() == 6);
        require(address(vault).balance == 16);
    }

    function testRequestAndExecute() external {
        OpalReleaseVault vault = new OpalReleaseVault();
        vm.deal(address(this), 30);
        vault.fund{value: 10}();
        vault.open{value: 10}(4);
        vm.expectEmit(true, false, false, true, address(vault));
        emit ReleaseRequested(address(this), 5, 2);
        vault.requestRelease(5);
        (uint256 amount, uint256 repayment) = vault.requestOf(address(this));
        require(amount == 5 && repayment == 2);
        vm.expectEmit(true, false, false, true, address(vault));
        emit ReleaseExecuted(address(this), 5, 2);
        vault.executeRelease{value: 2}();
        (uint256 collateral, uint256 debt) = vault.position(address(this));
        require(collateral == 5 && debt == 2 && vault.liquidity() == 8);
        (amount, repayment) = vault.requestOf(address(this));
        require(amount == 0 && repayment == 0);
    }

    function testCancelAndFullRelease() external {
        OpalReleaseVault vault = new OpalReleaseVault();
        vm.deal(address(this), 30);
        vault.fund{value: 10}();
        vault.open{value: 10}(4);
        vault.requestRelease(5);
        vault.cancelRelease();
        vault.requestRelease(10);
        vault.executeRelease{value: 4}();
        (uint256 collateral, uint256 debt) = vault.position(address(this));
        require(collateral == 0 && debt == 0 && vault.liquidity() == 10);
    }

    function testSeparateActors() external {
        OpalReleaseVault vault = new OpalReleaseVault();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(address(this), 20);
        vault.fund{value: 20}();
        vm.deal(alice, 10);
        vm.deal(bob, 12);
        vm.prank(alice);
        vault.open{value: 10}(4);
        vm.prank(bob);
        vault.open{value: 12}(6);
        vm.prank(alice);
        vault.requestRelease(5);
        (uint256 a, uint256 d) = vault.position(bob);
        require(a == 12 && d == 6);
        (a, d) = vault.requestOf(bob);
        require(a == 0 && d == 0);
    }

    function testZeroAndMissingPosition() external {
        OpalReleaseVault vault = new OpalReleaseVault();
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.fund();
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.open(0);
        vm.expectRevert(IContract.NoPosition.selector);
        vault.requestRelease(1);
        vm.expectRevert(IContract.NoRequest.selector);
        vault.cancelRelease();
    }

    function testInvalidAndInsufficientLoan() external {
        OpalReleaseVault vault = new OpalReleaseVault();
        vm.deal(address(this), 20);
        vm.expectRevert(IContract.InvalidAmount.selector);
        vault.open{value: 10}(6);
        vm.expectRevert(IContract.InsufficientLiquidity.selector);
        vault.open{value: 10}(4);
    }

    function testRequestErrorsAndPayment() external {
        OpalReleaseVault vault = new OpalReleaseVault();
        vm.deal(address(this), 30);
        vault.fund{value: 10}();
        vault.open{value: 10}(4);
        vm.expectRevert(IContract.PositionExists.selector);
        vault.open{value: 2}(1);
        vm.expectRevert(IContract.InvalidAmount.selector);
        vault.requestRelease(11);
        vault.requestRelease(5);
        vm.expectRevert(IContract.RequestExists.selector);
        vault.requestRelease(1);
        vm.expectRevert(IContract.IncorrectPayment.selector);
        vault.executeRelease{value: 1}();
        (uint256 amount, uint256 repayment) = vault.requestOf(address(this));
        require(amount == 5 && repayment == 2);
    }
}
