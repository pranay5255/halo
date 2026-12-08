// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {JuniperYieldBatchVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract JuniperYieldBatchVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testPreviewMatchesMintedSharesForOrderedBatch() external {
        MockERC20 token = new MockERC20();
        JuniperYieldBatchVault vault = new JuniperYieldBatchVault(address(token));
        address payer = address(0x2100);
        address alice = address(0x2101);
        address bob = address(0x2102);
        address carol = address(0x2103);

        token.mint(payer, 1000);

        address[] memory recipients = new address[](3);
        recipients[0] = alice;
        recipients[1] = bob;
        recipients[2] = carol;

        uint256[] memory assetsList = new uint256[](3);
        assetsList[0] = 100;
        assetsList[1] = 150;
        assetsList[2] = 250;

        uint256[] memory preview = vault.previewBatchDeposit(assetsList);
        uint256 expectedTotal;
        for (uint256 i = 0; i < preview.length; i++) {
            expectedTotal += preview[i];
            require(preview[i] > 0, "preview entry zero");
        }

        vm.prank(payer);
        uint256 minted = vault.batchDeposit(recipients, assetsList);

        require(minted == expectedTotal, "total minted differs from preview");
        require(vault.balanceOf(alice) == preview[0], "alice minted differs");
        require(vault.balanceOf(bob) == preview[1], "bob minted differs");
        require(vault.balanceOf(carol) == preview[2], "carol minted differs");
    }

    function testDirectDonationDoesNotBreakBatchPreviewToExecutionParity() external {
        MockERC20 token = new MockERC20();
        JuniperYieldBatchVault vault = new JuniperYieldBatchVault(address(token));
        address seeder = address(0x2200);
        address payer = address(0x2201);
        address alice = address(0x2202);
        address bob = address(0x2203);

        token.mint(seeder, 10);
        token.mint(payer, 1000);

        address[] memory seedRecipients = new address[](1);
        seedRecipients[0] = seeder;
        uint256[] memory seedAssets = new uint256[](1);
        seedAssets[0] = 10;

        vm.prank(seeder);
        vault.batchDeposit(seedRecipients, seedAssets);

        token.mint(address(vault), 500);

        address[] memory recipients = new address[](2);
        recipients[0] = alice;
        recipients[1] = bob;
        uint256[] memory assetsList = new uint256[](2);
        assetsList[0] = 200;
        assetsList[1] = 300;

        uint256[] memory preview = vault.previewBatchDeposit(assetsList);
        uint256 expectedTotal = preview[0] + preview[1];

        vm.prank(payer);
        uint256 minted = vault.batchDeposit(recipients, assetsList);

        require(minted == expectedTotal, "minted differs after donation");
        require(vault.balanceOf(alice) == preview[0], "alice preview mismatch after donation");
        require(vault.balanceOf(bob) == preview[1], "bob preview mismatch after donation");
    }

    function testFirstWeiDepositAndDirectDonationCannotDiluteLaterDepositor() external {
        MockERC20 token = new MockERC20();
        JuniperYieldBatchVault vault = new JuniperYieldBatchVault(address(token));
        address early = address(0x2300);
        address victim = address(0x2301);

        token.mint(early, 1);
        address[] memory earlyRecipients = new address[](1);
        earlyRecipients[0] = early;
        uint256[] memory earlyAssets = new uint256[](1);
        earlyAssets[0] = 1;
        vm.prank(early);
        vault.batchDeposit(earlyRecipients, earlyAssets);

        token.mint(address(vault), 10000);

        token.mint(victim, 5000);
        address[] memory recipients = new address[](1);
        recipients[0] = victim;
        uint256[] memory assetsList = new uint256[](1);
        assetsList[0] = 5000;
        vm.prank(victim);
        uint256 victimShares = vault.batchDeposit(recipients, assetsList);
        require(victimShares > 0, "a direct donation must not deny the later deposit");

        vm.prank(victim);
        uint256 recovered = vault.redeem(victimShares);

        require(recovered >= 4950, "later depositor must recover at least 99 percent of its deposit");
        require(vault.balanceOf(victim) == 0, "victim shares must be burned");
        require(vault.totalShares() > 0, "the early depositor must keep its shares");
    }
}
