// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MicaTierCounter} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract MicaTierCounterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testUnprivilegedCallerCannotInstallNewVersion() external {
        MicaTierCounter counter = new MicaTierCounter();
        address rogue = address(0xBAD1);

        vm.prank(rogue);
        try counter.installVersion(2, 3, 9, 1 wei, 2 wei, 3 wei) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        require(counter.activeVersion() == 1, "version changed");
        (uint256 tierOneLimit, uint256 tierTwoLimit, uint256 tierOnePrice, uint256 tierTwoPrice, uint256 tierThreePrice) = counter.currentTierConfig();
        require(tierOneLimit == 10, "tierOneLimit changed");
        require(tierTwoLimit == 25, "tierTwoLimit changed");
        require(tierOnePrice == 0.01 ether, "tierOnePrice changed");
        require(tierTwoPrice == 0.02 ether, "tierTwoPrice changed");
        require(tierThreePrice == 0.03 ether, "tierThreePrice changed");
    }

    function testRogueCallerCannotCheaplyRewriteTierPlanBeforeOwnPurchase() external {
        MicaTierCounter counter = new MicaTierCounter();
        address rogue = address(0xBAD2);
        vm.deal(rogue, 1 ether);

        uint256 honestQuote = counter.quoteFee(rogue, 12);
        require(honestQuote == 10 * 0.01 ether + 2 * 0.02 ether);

        vm.prank(rogue);
        try counter.installVersion(2, 1000, 2000, 1 wei, 1 wei, 1 wei) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        uint256 quoteAfterAttempt = counter.quoteFee(rogue, 12);
        require(quoteAfterAttempt == honestQuote, "quote changed after rogue attempt");

        vm.prank(rogue);
        counter.bump{value: quoteAfterAttempt}(12);
        require(counter.volumeOf(rogue) == 12, "volume mismatch");
        require(counter.counter() == 12, "counter mismatch");
    }

    function testOnlyAdminCanWithdrawCollectedFees() external {
        MicaTierCounter counter = new MicaTierCounter();
        address rogue = address(0xBAD3);
        vm.deal(address(this), 5 ether);

        uint256 fee = counter.quoteFee(address(this), 5);
        counter.bump{value: fee}(5);
        require(counter.collectedFees() == fee);

        vm.prank(rogue);
        try counter.withdrawFees(payable(rogue), fee) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        require(counter.collectedFees() == fee, "fees moved by rogue");
        require(rogue.balance == 0, "rogue received funds");
    }
}
