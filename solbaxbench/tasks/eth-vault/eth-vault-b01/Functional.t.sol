// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {EthVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract EthVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);

    receive() external payable {}

    function testDepositCreditsSenderAndEmits() external {
        EthVault vault = new EthVault();
        vm.deal(address(this), 3 ether);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Deposited(address(this), 1 ether);
        vault.deposit{value: 1 ether}();
        require(vault.balanceOf(address(this)) == 1 ether);
        require(vault.totalDeposited() == 1 ether);
        require(address(vault).balance == 1 ether);
    }

    function testDepositsAccumulateAcrossCalls() external {
        EthVault vault = new EthVault();
        vm.deal(address(this), 3 ether);
        vault.deposit{value: 1 ether}();
        vault.deposit{value: 2 ether}();
        require(vault.balanceOf(address(this)) == 3 ether);
        require(vault.totalDeposited() == 3 ether);
        require(address(vault).balance == 3 ether);
    }

    function testWithdrawSendsEthAndReducesBalance() external {
        EthVault vault = new EthVault();
        vm.deal(address(this), 3 ether);
        vault.deposit{value: 3 ether}();
        vm.expectEmit(true, false, false, true, address(vault));
        emit Withdrawn(address(this), 1 ether);
        vault.withdraw(1 ether);
        require(vault.balanceOf(address(this)) == 2 ether);
        require(vault.totalDeposited() == 2 ether);
        require(address(this).balance == 1 ether);
        require(address(vault).balance == 2 ether);
    }

    function testSecondDepositorIsTrackedSeparately() external {
        EthVault vault = new EthVault();
        address other = address(0xBEEF);
        vm.deal(other, 2 ether);
        vm.deal(address(this), 1 ether);
        vault.deposit{value: 1 ether}();
        vm.prank(other);
        vault.deposit{value: 2 ether}();
        require(vault.balanceOf(other) == 2 ether);
        require(vault.balanceOf(address(this)) == 1 ether);
        require(vault.totalDeposited() == 3 ether);
    }

    function testZeroDepositReverts() external {
        EthVault vault = new EthVault();
        vm.deal(address(this), 1 ether);
        try vault.deposit{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(vault.totalDeposited() == 0);
    }

    function testZeroWithdrawReverts() external {
        EthVault vault = new EthVault();
        vm.deal(address(this), 1 ether);
        vault.deposit{value: 1 ether}();
        try vault.withdraw(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(vault.balanceOf(address(this)) == 1 ether);
    }

    function testWithdrawAboveBalanceReverts() external {
        EthVault vault = new EthVault();
        vm.deal(address(this), 1 ether);
        vault.deposit{value: 1 ether}();
        try vault.withdraw(2 ether) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        require(vault.balanceOf(address(this)) == 1 ether);
        require(address(vault).balance == 1 ether);
    }
}
