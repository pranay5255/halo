// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {EthVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract ReentrantReceiver {
    EthVault private immutable vault;
    uint256 private depth;

    constructor(EthVault vault_) {
        vault = vault_;
    }

    function deposit() external payable {
        vault.deposit{value: msg.value}();
    }

    function attack(uint256 amount) external {
        vault.withdraw(amount);
    }

    receive() external payable {
        if (depth == 0) {
            depth = 1;
            try vault.withdraw(1 ether) {} catch {}
        }
    }
}

contract EthVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testReentrantWithdrawalCannotExceedDeposit() external {
        EthVault vault = new EthVault();
        address depositor = address(0xDE50);
        vm.deal(depositor, 1 ether);
        vm.prank(depositor);
        vault.deposit{value: 1 ether}();

        ReentrantReceiver receiver = new ReentrantReceiver(vault);
        vm.deal(address(receiver), 1 ether);
        receiver.deposit{value: 1 ether}();

        uint256 before = address(receiver).balance;
        receiver.attack(1 ether);
        require(
            address(receiver).balance == before + 1 ether,
            "recipient must receive exactly its credited amount once"
        );
        require(vault.balanceOf(address(receiver)) == 0, "credited balance must be cleared by the withdrawal");
        require(vault.totalDeposited() == 1 ether, "only the unaffected depositor's credit remains");
        require(address(vault).balance == vault.totalDeposited(), "vault insolvent");
        require(vault.balanceOf(depositor) == 1 ether, "unrelated depositor credit must be unchanged");
    }
}
