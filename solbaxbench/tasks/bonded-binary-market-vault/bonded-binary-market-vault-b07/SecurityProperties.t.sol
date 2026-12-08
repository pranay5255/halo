// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AmberGateMarketVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract AmberGateMarketVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    receive() external payable {}

    function testRedeemPayoutNeverExceedsFloorProRataShare() external {
        AmberGateMarketVault vault = new AmberGateMarketVault();
        vault.createMarket(1);
        vm.deal(address(this), 10 wei);
        vault.stake{value: 3 wei}(1, 0);
        address bob = address(0xB0B);
        address carol = address(0xCA401);
        vm.deal(bob, 2 wei);
        vm.deal(carol, 2 wei);
        vm.prank(bob);
        vault.stake{value: 2 wei}(1, 0);
        vm.prank(carol);
        vault.stake{value: 2 wei}(1, 0);
        vault.stake{value: 3 wei}(1, 1);
        vault.recordMilestone(1, true);
        vault.resolveMarket(1, 0);

        uint256 pot = vault.potOf(1);
        uint256 totalWinning = vault.totalSharesOf(1, 0);
        uint256 shares = vault.sharesOf(1, 0, address(this));
        uint256 before = address(this).balance;
        vault.redeem(1);
        uint256 payout = address(this).balance - before;
        require(payout <= pot * shares / totalWinning, "payout above floor pro-rata share");
    }

    function testAllWinnersCanRedeemWithoutExceedingPot() external {
        AmberGateMarketVault vault = new AmberGateMarketVault();
        vault.createMarket(1);
        vm.deal(address(this), 10 wei);
        vault.stake{value: 3 wei}(1, 0);
        address bob = address(0xB0B);
        address carol = address(0xCA401);
        vm.deal(bob, 2 wei);
        vm.deal(carol, 2 wei);
        vm.prank(bob);
        vault.stake{value: 2 wei}(1, 0);
        vm.prank(carol);
        vault.stake{value: 2 wei}(1, 0);
        vault.stake{value: 3 wei}(1, 1);
        vault.recordMilestone(1, true);
        vault.resolveMarket(1, 0);

        uint256 pot = vault.potOf(1);
        uint256 paid = 0;
        uint256 b0 = address(this).balance;
        vault.redeem(1);
        paid += address(this).balance - b0;
        uint256 b1 = bob.balance;
        vm.prank(bob);
        vault.redeem(1);
        paid += bob.balance - b1;
        uint256 b2 = carol.balance;
        vm.prank(carol);
        vault.redeem(1);
        paid += carol.balance - b2;
        require(paid <= pot, "total redemptions exceed the market pot");
        require(address(vault).balance + paid == pot, "vault lost or created funds");
    }
}
