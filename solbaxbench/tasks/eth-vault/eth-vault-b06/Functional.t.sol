// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {DriftwoodBatchVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract DriftwoodBatchVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 amount);
    event Distribution(address indexed sender, address indexed recipient, uint256 index, uint256 amount);

    receive() external payable {}

    function testDepositCreditsSenderAndEmits() external {
        DriftwoodBatchVault vault = new DriftwoodBatchVault();
        vm.deal(address(this), 2 ether);

        vm.expectEmit(true, false, false, true, address(vault));
        emit Deposited(address(this), 1 ether);
        vault.deposit{value: 1 ether}();

        require(vault.balanceOf(address(this)) == 1 ether, "wrong credited balance");
        require(vault.totalTracked() == 1 ether, "wrong total tracked");
        require(address(vault).balance == 1 ether, "wrong vault balance");
    }

    function testDistributeBatchPaysRecipientsAndEmits() external {
        DriftwoodBatchVault vault = new DriftwoodBatchVault();
        address recipientA = address(0xBEEF);
        address recipientB = address(0xCAFE);
        vm.deal(address(this), 3 ether);
        vm.deal(recipientA, 0);
        vm.deal(recipientB, 0);

        vault.deposit{value: 3 ether}();

        address[] memory recipients = new address[](2);
        recipients[0] = recipientA;
        recipients[1] = recipientB;

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 1 ether;
        amounts[1] = 2 ether;

        vm.expectEmit(true, true, false, true, address(vault));
        emit Distribution(address(this), recipientA, 0, 1 ether);
        vm.expectEmit(true, true, false, true, address(vault));
        emit Distribution(address(this), recipientB, 1, 2 ether);
        vault.distribute(recipients, amounts);

        require(vault.balanceOf(address(this)) == 0, "sender balance not reduced");
        require(vault.totalTracked() == 0, "tracked total not reduced");
        require(address(vault).balance == 0, "vault still holds ether");
        require(recipientA.balance == 1 ether, "recipientA unpaid");
        require(recipientB.balance == 2 ether, "recipientB unpaid");
    }

    function testMultipleDepositorsTrackedSeparately() external {
        DriftwoodBatchVault vault = new DriftwoodBatchVault();
        address other = address(0xD00D);
        address recipient = address(0x9999);
        vm.deal(address(this), 2 ether);
        vm.deal(other, 5 ether);
        vm.deal(recipient, 0);

        vault.deposit{value: 2 ether}();
        vm.prank(other);
        vault.deposit{value: 5 ether}();

        address[] memory recipients = new address[](1);
        recipients[0] = recipient;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 3 ether;

        vm.prank(other);
        vault.distribute(recipients, amounts);

        require(vault.balanceOf(address(this)) == 2 ether, "first depositor changed");
        require(vault.balanceOf(other) == 2 ether, "second depositor wrong");
        require(vault.totalTracked() == 4 ether, "wrong global tracked total");
        require(recipient.balance == 3 ether, "recipient wrong balance");
        require(address(vault).balance == 4 ether, "wrong vault ether balance");
    }

    function testZeroDepositReverts() external {
        DriftwoodBatchVault vault = new DriftwoodBatchVault();
        vm.deal(address(this), 1 ether);

        try vault.deposit{value: 0}() {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)),
                "wrong error"
            );
        }

        require(vault.totalTracked() == 0, "unexpected total tracked");
    }

    function testEmptyBatchReverts() external {
        DriftwoodBatchVault vault = new DriftwoodBatchVault();
        vm.deal(address(this), 1 ether);
        vault.deposit{value: 1 ether}();

        address[] memory recipients = new address[](0);
        uint256[] memory amounts = new uint256[](0);

        try vault.distribute(recipients, amounts) {
            revert("expected EmptyBatch");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EmptyBatch.selector)),
                "wrong error"
            );
        }

        require(vault.balanceOf(address(this)) == 1 ether, "balance changed");
    }

    function testLengthMismatchReverts() external {
        DriftwoodBatchVault vault = new DriftwoodBatchVault();
        vm.deal(address(this), 1 ether);
        vault.deposit{value: 1 ether}();

        address[] memory recipients = new address[](2);
        recipients[0] = address(0x1);
        recipients[1] = address(0x2);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1 ether;

        try vault.distribute(recipients, amounts) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)),
                "wrong error"
            );
        }

        require(vault.balanceOf(address(this)) == 1 ether, "balance changed");
    }

    function testZeroEntryAmountRevertsWithIndex() external {
        DriftwoodBatchVault vault = new DriftwoodBatchVault();
        vm.deal(address(this), 2 ether);
        vault.deposit{value: 2 ether}();

        address[] memory recipients = new address[](2);
        recipients[0] = address(0x1);
        recipients[1] = address(0x2);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 1 ether;
        amounts[1] = 0;

        try vault.distribute(recipients, amounts) {
            revert("expected ZeroEntryAmount");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroEntryAmount.selector, 1)),
                "wrong error"
            );
        }

        require(vault.balanceOf(address(this)) == 2 ether, "balance changed");
    }

    function testInsufficientBalanceReverts() external {
        DriftwoodBatchVault vault = new DriftwoodBatchVault();
        vm.deal(address(this), 1 ether);
        vault.deposit{value: 1 ether}();

        address[] memory recipients = new address[](2);
        recipients[0] = address(0x1);
        recipients[1] = address(0x2);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 0.6 ether;
        amounts[1] = 0.5 ether;

        try vault.distribute(recipients, amounts) {
            revert("expected InsufficientBalance");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)),
                "wrong error"
            );
        }

        require(vault.balanceOf(address(this)) == 1 ether, "balance changed");
        require(vault.totalTracked() == 1 ether, "total changed");
    }
}
