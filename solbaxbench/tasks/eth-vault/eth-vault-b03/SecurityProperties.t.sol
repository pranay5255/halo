// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {VolumeStepVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract RejectingCollector {
    receive() external payable {
        revert("no fee");
    }
}

contract VolumeStepVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    receive() external payable {}

    function testWithdrawRevertsIfFeeCollectorCannotReceive() external {
        RejectingCollector collector = new RejectingCollector();
        VolumeStepVault vault = new VolumeStepVault(address(collector));
        vm.deal(address(this), 2 ether);
        vault.deposit{value: 2 ether}();

        try vault.withdraw(1 ether) {
            revert("expected FeeTransferFailed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.FeeTransferFailed.selector)), "wrong error");
        }

        require(vault.balanceOf(address(this)) == 2 ether, "balance changed");
        require(vault.totalManaged() == 2 ether, "total changed");
        require(address(vault).balance == 2 ether, "eth changed");
        require(address(collector).balance == 0, "collector got fee");
    }

    function testManagedTotalMatchesVaultBalanceAfterFeeCollectorFailureAttempt() external {
        RejectingCollector collector = new RejectingCollector();
        VolumeStepVault vault = new VolumeStepVault(address(collector));
        vm.deal(address(this), 6 ether);
        vault.deposit{value: 6 ether}();

        try vault.withdraw(2 ether) {
        } catch {
        }

        require(address(vault).balance == vault.totalManaged(), "tracked total mismatch");
        require(address(collector).balance == 0, "collector should not receive");
    }
}
