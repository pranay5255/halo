// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MoorlandAllowanceVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract WithdrawalReceiver {
    IContract private immutable vault;
    bool private entered;

    constructor(IContract vault_) { vault = vault_; }

    function deposit() external payable { vault.deposit{value: msg.value}(); }
    function take() external { vault.withdraw(1 ether, payable(address(this))); }

    receive() external payable {
        if (!entered) {
            entered = true;
            try vault.withdraw(1 ether, payable(address(this))) {} catch {}
        }
    }
}

contract MoorlandAllowanceVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testCallbackCannotSpendOneCreditTwice() external {
        MoorlandAllowanceVault vault = new MoorlandAllowanceVault();
        address other = address(0xB0B);
        vm.deal(other, 1 ether);
        vm.prank(other);
        vault.deposit{value: 1 ether}();
        WithdrawalReceiver receiver = new WithdrawalReceiver(IContract(address(vault)));
        vm.deal(address(this), 1 ether);
        receiver.deposit{value: 1 ether}();
        vault.setAllowance(address(receiver), 1 ether);
        receiver.take();
        require(address(receiver).balance == 1 ether, "paid more than credit");
        require(vault.creditOf(address(receiver)) == 0);
        require(vault.allowanceOf(address(receiver)) == 0);
        require(vault.creditOf(other) == 1 ether);
        require(vault.totalCredits() == 1 ether && address(vault).balance == 1 ether);
    }
}
