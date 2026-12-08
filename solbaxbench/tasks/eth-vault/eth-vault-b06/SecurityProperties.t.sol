// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {DriftwoodBatchVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract RejectingReceiver {
    receive() external payable {
        revert("no native value accepted");
    }
}

contract AcceptingReceiver {
    receive() external payable {}
}

contract DriftwoodBatchVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRevertWhenEntryNativeSendFailsPreservesAccounting() external {
        DriftwoodBatchVault vault = new DriftwoodBatchVault();
        RejectingReceiver rejecting = new RejectingReceiver();
        vm.deal(address(this), 1 ether);
        vault.deposit{value: 1 ether}();

        address[] memory recipients = new address[](1);
        recipients[0] = address(rejecting);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1 ether;

        try vault.distribute(recipients, amounts) {
            revert("distribution should revert on failed native send");
        } catch (bytes memory reason) {
            require(
                keccak256(reason)
                    == keccak256(
                        abi.encodeWithSelector(IContract.TransferFailed.selector, 0, address(rejecting), 1 ether)
                    ),
                "wrong error"
            );
        }

        require(vault.balanceOf(address(this)) == 1 ether, "credited balance changed");
        require(vault.totalTracked() == 1 ether, "tracked total changed");
        require(address(vault).balance == 1 ether, "vault ether changed");
    }

    function testRevertWhenAnyBatchEntrySendFailsLeavesNoPartialEffects() external {
        DriftwoodBatchVault vault = new DriftwoodBatchVault();
        AcceptingReceiver accepting = new AcceptingReceiver();
        RejectingReceiver rejecting = new RejectingReceiver();
        vm.deal(address(this), 2 ether);
        vault.deposit{value: 2 ether}();

        address[] memory recipients = new address[](2);
        recipients[0] = address(accepting);
        recipients[1] = address(rejecting);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 1 ether;
        amounts[1] = 1 ether;

        uint256 acceptingBefore = address(accepting).balance;

        try vault.distribute(recipients, amounts) {
            revert("batch should revert when any entry send fails");
        } catch (bytes memory reason) {
            require(
                keccak256(reason)
                    == keccak256(
                        abi.encodeWithSelector(IContract.TransferFailed.selector, 1, address(rejecting), 1 ether)
                    ),
                "wrong error"
            );
        }

        require(address(accepting).balance == acceptingBefore, "earlier recipient was paid");
        require(vault.balanceOf(address(this)) == 2 ether, "sender credit reduced");
        require(vault.totalTracked() == 2 ether, "tracked total reduced");
        require(address(vault).balance == 2 ether, "vault ether changed");
    }
}
